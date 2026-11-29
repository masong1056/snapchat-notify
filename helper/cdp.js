"use strict";

const { allowedTarget, allowedOrigin, debugWebSocket, notificationRecords } = require("./lib");
const { hookSource } = require("./hook");

function appPage(info) {
  if (!allowedTarget(info) || info.type !== "page") return false;
  const pathname = new URL(info.url).pathname;
  return pathname === "/web" || pathname.startsWith("/web/");
}

class CdpWatcher {
  constructor({ config, options, record, observe = () => {}, onState = () => {}, fetchImpl = fetch, WebSocketImpl = WebSocket, retryDelay = 3000 }) {
    this.config = config;
    this.options = options;
    this.record = record;
    this.observe = observe;
    this.onState = onState;
    this.fetchImpl = fetchImpl;
    this.WebSocketImpl = WebSocketImpl;
    this.retryDelay = retryDelay;
    this.nextId = 0;
    this.pending = new Map();
    this.targets = new Map();
    this.sessions = new Map();
    this.attaching = new Set();
    this.pageIds = new Set();
    this.connected = false;
    this.stopped = false;
  }

  notifyState() {
    let reason = "debug-port-unreachable";
    if (this.connected) {
      reason = this.pageIds.size ? "page-unattached" : "page-missing";
      if ([...this.pageIds].some((id) => this.targets.get(id)?.hookReady)) reason = "none";
    }
    try { this.onState(reason === "none", reason); } catch {
      this.failure = new Error("Cannot update local monitoring state.");
      this.stop();
    }
  }

  health(health, fields = {}) {
    this.record({ record_type: "health", observed_at: new Date().toISOString(), health, ...fields });
  }

  async request(method, params = {}, sessionId) {
    if (!this.socket || this.socket.readyState !== 1) throw new Error("CDP disconnected");
    const id = ++this.nextId;
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error("CDP request timed out"));
      }, 10000);
      this.pending.set(id, { resolve, reject, timer });
      try {
        this.socket.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
      } catch (error) {
        clearTimeout(timer);
        this.pending.delete(id);
        reject(error);
      }
    });
  }

  async detach(targetId) {
    const sessionId = this.targets.get(targetId)?.sessionId;
    if (!sessionId) return;
    this.sessions.delete(sessionId);
    this.targets.delete(targetId);
    this.notifyState();
    await this.request("Target.detachFromTarget", { sessionId });
  }

  async consider(info) {
    if (!info || typeof info.targetId !== "string") return;
    const id = info.targetId;
    if (appPage(info)) this.pageIds.add(id); else this.pageIds.delete(id);
    this.notifyState();
    const existing = this.targets.get(id);
    if (!allowedTarget(info)) {
      if (existing) await this.detach(id);
      return;
    }
    if (existing) {
      existing.info = info;
      if (appPage(info) && !existing.hookReady && !this.attaching.has(id)) {
        try {
          const result = await this.request("Runtime.evaluate", { expression: hookSource, returnByValue: true }, existing.sessionId);
          existing.hookReady = !result.exceptionDetails && Array.isArray(result.result?.value) &&
            result.result.value.some((hook) => ["page-notification", "page-show-notification"].includes(hook));
          this.notifyState();
        } catch { this.health("hook-install-failed", { target_type: info.type }); }
      }
      return;
    }
    if (this.attaching.has(id)) return;
    this.attaching.add(id);
    try {
      const latest = (await this.request("Target.getTargetInfo", { targetId: id })).targetInfo;
      if (!allowedTarget(latest)) return;
      const { sessionId } = await this.request("Target.attachToTarget", { targetId: id, flatten: true });
      this.targets.set(id, { info: latest, sessionId });
      this.sessions.set(sessionId, { targetId: id, type: latest.type, contexts: new Map() });
      const verified = (await this.request("Target.getTargetInfo", { targetId: id })).targetInfo;
      if (!allowedTarget(verified)) {
        await this.detach(id);
        return;
      }
      this.targets.get(id).info = verified;
      this.health("target-attached", { target_type: latest.type });
      await this.request("Runtime.enable", {}, sessionId);
      await this.request("Runtime.addBinding", { name: "__snapNotifyBinding" }, sessionId);
      if (latest.type === "page") {
        await this.request("Page.enable", {}, sessionId);
        await this.request("Page.addScriptToEvaluateOnNewDocument", { source: hookSource }, sessionId);
      }
      const evaluated = await this.request("Runtime.evaluate", { expression: hookSource, returnByValue: true }, sessionId);
      if (evaluated.exceptionDetails) throw new Error("Hook evaluation failed");
      const hooks = Array.isArray(evaluated.result?.value) ? evaluated.result.value.filter((value) =>
        ["page-notification", "page-show-notification", "worker-show-notification"].includes(value)) : [];
      this.targets.get(id).hookReady = latest.type === "page" &&
        hooks.some((hook) => ["page-notification", "page-show-notification"].includes(hook));
      this.notifyState();
      this.health(hooks.length ? "hook-installed" : "hook-unavailable", { target_type: latest.type, hooks });
    } catch (error) {
      this.health("hook-install-failed", { target_type: info.type });
      if (this.targets.has(id)) {
        try { await this.detach(id); } catch { this.targets.delete(id); }
      }
    } finally {
      this.attaching.delete(id);
    }
  }

  handleMessage(event) {
    let message;
    try { message = JSON.parse(event.data); } catch { this.health("invalid-cdp-message"); return; }
    if (message.id !== undefined) {
      const pending = this.pending.get(message.id);
      if (!pending) return;
      clearTimeout(pending.timer);
      this.pending.delete(message.id);
      if (message.error) pending.reject(new Error("CDP command failed"));
      else pending.resolve(message.result || {});
      return;
    }
    if (message.method === "Target.targetCreated" || message.method === "Target.targetInfoChanged") {
      this.consider(message.params?.targetInfo).catch(() => this.health("target-error"));
    } else if (message.method === "Target.targetDestroyed") {
      const target = this.targets.get(message.params?.targetId);
      if (target) this.sessions.delete(target.sessionId);
      this.targets.delete(message.params?.targetId);
      this.pageIds.delete(message.params?.targetId);
      this.notifyState();
    } else if (message.method === "Target.detachedFromTarget") {
      const session = this.sessions.get(message.params?.sessionId);
      if (session) this.targets.delete(session.targetId);
      this.sessions.delete(message.params?.sessionId);
      this.notifyState();
    } else if (message.method === "Runtime.executionContextCreated") {
      const session = this.sessions.get(message.sessionId);
      const context = message.params?.context;
      if (session && context && Number.isInteger(context.id)) {
        session.contexts.set(context.id, allowedOrigin(context.origin) ||
          (session.type === "service_worker" && context.auxData?.isDefault === true && !context.origin));
      }
    } else if (message.method === "Runtime.executionContextDestroyed") {
      this.sessions.get(message.sessionId)?.contexts.delete(message.params?.executionContextId);
    } else if (message.method === "Runtime.executionContextsCleared") {
      const session = this.sessions.get(message.sessionId);
      session?.contexts.clear();
      const target = session && this.targets.get(session.targetId);
      if (target && session.type === "page") target.hookReady = false;
      this.notifyState();
    } else if (message.method === "Runtime.bindingCalled") {
      const session = this.sessions.get(message.sessionId);
      const params = message.params;
      if (!session || !session.contexts.get(params?.executionContextId) ||
          params.name !== "__snapNotifyBinding" || typeof params.payload !== "string" || params.payload.length > 32768) return;
      let payload;
      try { payload = JSON.parse(params.payload); } catch { this.health("invalid-hook-report"); return; }
      if (!payload || typeof payload !== "object") { this.health("invalid-hook-report"); return; }
      if (payload.kind === "hook-error") { this.health("hook-report-failed"); return; }
      if ((session.type === "page" && payload.hook === "worker-show-notification") ||
          (session.type === "service_worker" && payload.hook !== "worker-show-notification")) return;
      const result = notificationRecords(payload, this.config, this.options);
      if (result) {
        let discovering = false;
        if (!result.record.is_target && !result.ambiguous) {
          try { discovering = this.observe(payload) === true; }
          catch {
            console.error("Contact discovery is unavailable; no contact was recorded.");
            discovering = true;
          }
        }
        try {
          if (!discovering) {
            const trigger = this.config.trigger;
            const sender = result.record.is_target && result.record.identity_basis === "uuid-candidate" &&
              trigger?.enabled && !trigger.dryRun && trigger.shortcut &&
              trigger.shortcutInputFields.includes("sender") && typeof payload.title === "string" ? payload.title.slice(0, 512) : undefined;
            this.record(result.record, undefined, sender, result.target);
            if (result.raw) this.record(result.raw, true);
          }
        } catch {
          this.failure = new Error("Cannot write local notification log.");
          this.stop();
        }
        if (result.record.is_target && !this.failure) {
          try { this.observe(payload, true, result.target); }
          catch { console.error("Contact discovery is unavailable; no contact was recorded."); }
        }
      }
    }
  }

  async connect() {
    const response = await this.fetchImpl("http://127.0.0.1:9222/json/version", { signal: AbortSignal.timeout(3000), redirect: "error" });
    if (!response.ok) throw new Error("Chrome debugging endpoint unavailable");
    const data = await response.json();
    const url = debugWebSocket(data.webSocketDebuggerUrl);
    const socket = new this.WebSocketImpl(url);
    this.socket = socket;
    try {
      await new Promise((resolve, reject) => {
        const timer = setTimeout(() => {
          socket.close();
          reject(new Error("CDP connection timed out"));
        }, 5000);
        socket.addEventListener("open", () => { clearTimeout(timer); resolve(); }, { once: true });
        socket.addEventListener("error", () => { clearTimeout(timer); reject(new Error("CDP connection failed")); }, { once: true });
        socket.addEventListener("close", () => { clearTimeout(timer); reject(new Error("CDP connection closed")); }, { once: true });
      });
    } catch (error) {
      socket.close();
      throw error;
    }
    socket.addEventListener("message", (event) => this.handleMessage(event));
    const closed = new Promise((resolve) => socket.addEventListener("close", resolve, { once: true }));
    let refreshing = false;
    let refresh;
    try {
      this.health("cdp-connected");
      this.connected = true;
      this.notifyState();
      refresh = setInterval(async () => {
        if (refreshing) return;
        refreshing = true;
        try {
          const { targetInfos } = await this.request("Target.getTargets");
          this.connected = true;
          this.pageIds = new Set(targetInfos.filter(appPage).map((info) => info.targetId));
          for (const info of targetInfos) await this.consider(info);
          this.notifyState();
        } catch {
          if (socket.readyState === 1) {
            this.connected = false;
            this.notifyState();
            this.health("target-scan-failed");
          }
        } finally {
          refreshing = false;
        }
      }, 5000);
      await this.request("Target.setDiscoverTargets", { discover: true });
      const { targetInfos } = await this.request("Target.getTargets");
      this.pageIds = new Set(targetInfos.filter(appPage).map((info) => info.targetId));
      this.notifyState();
      for (const info of targetInfos) await this.consider(info);
      await closed;
    } finally {
      clearInterval(refresh);
      socket.close();
      for (const pending of this.pending.values()) {
        clearTimeout(pending.timer);
        pending.reject(new Error("CDP disconnected"));
      }
      this.pending.clear();
      this.targets.clear();
      this.sessions.clear();
      this.attaching.clear();
      this.pageIds.clear();
      this.connected = false;
      this.notifyState();
      this.health("disconnected");
    }
  }

  async run() {
    let offline = false;
    while (!this.stopped) {
      try {
        await this.connect();
        offline = false;
      } catch (error) {
        if (error.message.startsWith("Refusing")) throw error;
        if (!offline && !this.stopped) {
          this.health("disconnected");
          console.error("Chrome debugging connection unavailable; retrying on loopback.");
        }
        offline = true;
      }
      if (!this.stopped) await new Promise((resolve) => setTimeout(resolve, this.retryDelay));
    }
    if (this.failure) throw this.failure;
  }

  stop() {
    this.stopped = true;
    this.socket?.close();
  }
}

module.exports = { CdpWatcher, appPage };

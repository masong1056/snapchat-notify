"use strict";

const { allowedTarget, allowedOrigin, debugWebSocket, notificationRecords } = require("./lib");
const { hookSource } = require("./hook");
const { effectiveActions } = require("./config");

const pageReadyProbe = `document.readyState === "complete" && location.protocol === "https:" &&
  ["www.snapchat.com", "web.snapchat.com"].includes(location.hostname) && !location.port`;
const SETTLE_MS = 1500;
const WORKER_WAIT_MS = 10000;

function appPage(info) {
  if (!allowedTarget(info) || info.type !== "page") return false;
  const pathname = new URL(info.url).pathname;
  return pathname === "/web" || pathname.startsWith("/web/");
}

class CdpWatcher {
  constructor({ config, options, record, observe = () => {}, onState = () => {}, fetchImpl = fetch, WebSocketImpl = WebSocket,
    retryDelay = 3000, scanInterval = 5000, now = Date.now, onCrash = () => {} }) {
    this.config = config;
    this.options = options;
    this.record = record;
    this.observe = observe;
    this.onState = onState;
    this.fetchImpl = fetchImpl;
    this.WebSocketImpl = WebSocketImpl;
    this.retryDelay = retryDelay;
    this.scanInterval = scanInterval;
    this.now = now;
    this.onCrash = onCrash;
    this.lastCrash = new Map();
    this.nextId = 0;
    this.pending = new Map();
    this.targets = new Map();
    this.sessions = new Map();
    this.attaching = new Set();
    this.pageIds = new Set();
    this.workerReleaseAt = null;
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

  async installPageHook(id, target) {
    if (this.attaching.has(id)) return;
    this.attaching.add(id);
    const generation = target.generation;
    const current = () => this.targets.get(id) === target && target.generation === generation;
    try {
      const latest = (await this.request("Target.getTargetInfo", { targetId: id })).targetInfo;
      if (!current()) return;
      if (!allowedTarget(latest) || latest.type !== "page") {
        await this.detach(id);
        return;
      }
      if (latest.url !== target.info.url) {
        target.info = latest;
        target.readySince = null;
        target.hookReady = false;
        target.generation++;
        this.notifyState();
        return;
      }
      const probe = await this.request("Runtime.evaluate", { expression: pageReadyProbe, returnByValue: true }, target.sessionId);
      if (!current()) return;
      if (probe.exceptionDetails || probe.result?.value !== true) {
        target.readySince = null;
        target.hookReady = false;
        this.notifyState();
        return;
      }
      if (target.readySince === null) {
        target.readySince = this.now();
        return;
      }
      if (this.now() - target.readySince < SETTLE_MS) return;
      const verified = (await this.request("Target.getTargetInfo", { targetId: id })).targetInfo;
      if (!current()) return;
      if (!allowedTarget(verified) || verified.type !== "page" || verified.url !== target.info.url) {
        target.readySince = null;
        target.hookReady = false;
        target.generation++;
        this.notifyState();
        return;
      }
      if (!target.scriptRegistered) {
        await this.request("Page.addScriptToEvaluateOnNewDocument", { source: hookSource }, target.sessionId);
        if (this.targets.get(id) === target) target.scriptRegistered = true;
        if (!current()) return;
      }
      const expression = `(${pageReadyProbe}) ? ${hookSource} : []`;
      const evaluated = await this.request("Runtime.evaluate", { expression, returnByValue: true }, target.sessionId);
      if (!current()) return;
      if (evaluated.exceptionDetails) throw new Error("Hook evaluation failed");
      const hooks = Array.isArray(evaluated.result?.value) ? evaluated.result.value.filter((value) =>
        ["page-notification", "page-show-notification"].includes(value)) : [];
      target.hookReady = hooks.length > 0;
      if (!target.hookReady) target.readySince = null;
      this.notifyState();
      this.health(hooks.length ? "hook-installed" : "hook-unavailable", { target_type: "page", hooks });
    } catch {
      if (current()) {
        target.readySince = null;
        target.hookReady = false;
        this.notifyState();
        this.health("hook-install-failed", { target_type: "page" });
      }
    } finally {
      this.attaching.delete(id);
    }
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
      if (existing.info.url !== info.url) {
        existing.readySince = null;
        existing.hookReady = false;
        existing.generation++;
      }
      existing.info = info;
      this.notifyState();
      if (info.type === "page" && !existing.hookReady) await this.installPageHook(id, existing);
      return;
    }
    if (info.type === "service_worker" &&
        ![...this.pageIds].some((pageId) => this.targets.get(pageId)?.hookReady)) {
      if (this.workerReleaseAt === null) this.workerReleaseAt = this.now() + WORKER_WAIT_MS;
      if (this.now() < this.workerReleaseAt) return;
    }
    if (this.attaching.has(id)) return;
    this.attaching.add(id);
    try {
      const latest = (await this.request("Target.getTargetInfo", { targetId: id })).targetInfo;
      if (!allowedTarget(latest)) return;
      const { sessionId } = await this.request("Target.attachToTarget", { targetId: id, flatten: true });
      this.targets.set(id, { info: latest, sessionId, generation: 0, readySince: null, scriptRegistered: false, hookReady: false });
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
        // Optional: the browser-level Target.targetCrashed event also reports renderer crashes.
        await this.request("Inspector.enable", {}, sessionId).catch(() => {});
      } else {
        const evaluated = await this.request("Runtime.evaluate", { expression: hookSource, returnByValue: true }, sessionId);
        if (evaluated.exceptionDetails) throw new Error("Hook evaluation failed");
        const hooks = Array.isArray(evaluated.result?.value) ? evaluated.result.value.filter((value) =>
          value === "worker-show-notification") : [];
        this.health(hooks.length ? "hook-installed" : "hook-unavailable", { target_type: latest.type, hooks });
      }
    } catch (error) {
      this.health("hook-install-failed", { target_type: info.type });
      if (this.targets.has(id)) {
        try { await this.detach(id); } catch { this.targets.delete(id); }
      }
    } finally {
      this.attaching.delete(id);
    }
    const target = this.targets.get(id);
    if (target?.info.type === "page") await this.installPageHook(id, target);
  }

  crashed(targetId) {
    const known = this.targets.get(targetId)?.info ?? null;
    if (!this.pageIds.has(targetId) && known?.type !== "page") return;
    const at = this.now();
    if (at - (this.lastCrash.get(targetId) ?? -Infinity) < 2000) return;
    this.lastCrash.set(targetId, at);
    this.health("page-crashed", { target_type: "page" });
    try { this.onCrash(); } catch { this.health("crash-handler-failed"); }
  }

  /** Asks Chrome to reload the Snapchat tab. Resolves false when that is not possible. */
  async reloadPage() {
    const ids = [...this.pageIds];
    if (!ids.length) return false;
    for (const id of ids) {
      try {
        const existing = this.targets.get(id);
        if (existing) { await this.request("Page.reload", {}, existing.sessionId); continue; }
        const { sessionId } = await this.request("Target.attachToTarget", { targetId: id, flatten: true });
        try { await this.request("Page.reload", {}, sessionId); } finally {
          await this.request("Target.detachFromTarget", { sessionId }).catch(() => {});
        }
      } catch { return false; }
    }
    return true;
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
    if (message.method === "Target.targetCrashed") {
      if (typeof message.params?.targetId === "string") this.crashed(message.params.targetId);
    } else if (message.method === "Inspector.targetCrashed") {
      const session = this.sessions.get(message.sessionId);
      if (session) this.crashed(session.targetId);
    } else if (message.method === "Target.targetCreated" || message.method === "Target.targetInfoChanged") {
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
      if (target && session.type === "page") {
        target.hookReady = false;
        target.readySince = null;
        target.generation++;
      }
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
              trigger?.enabled && !trigger.dryRun &&
              effectiveActions(trigger).some((action) => action.enabled && action.inputFields.includes("sender")) && typeof payload.title === "string" ? payload.title.slice(0, 512) : undefined;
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
      }, this.scanInterval);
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
      this.workerReleaseAt = null;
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

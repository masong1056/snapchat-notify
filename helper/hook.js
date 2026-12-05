"use strict";

function installNotificationHooks() {
  const host = globalThis.location?.hostname;
  if (globalThis.location?.protocol !== "https:" || !["www.snapchat.com", "web.snapchat.com"].includes(host)) return [];
  const marker = Symbol.for("snap-notify.cdp-hook.v1");
  if (globalThis[marker]) return globalThis[marker];
  const installed = [];
  const keys = new Set(["body", "tag", "data", "icon", "badge", "dir", "lang", "renotify", "requireInteraction", "silent", "timestamp", "vibrate", "actions", "image"]);
  const uuidPattern = /\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b/gi;

  function report(hook, title, options) {
    try {
      const descriptors = options && typeof options === "object" ? Object.getOwnPropertyDescriptors(options) : {};
      const read = (key) => descriptors[key] && Object.hasOwn(descriptors[key], "value") ? descriptors[key].value : undefined;
      const body = read("body");
      const uuids = new Set();
      const visit = (value, depth) => {
        if (typeof value === "string") {
          for (const match of value.slice(0, 4096).match(uuidPattern) || []) uuids.add(match.toLowerCase());
        } else if (value && typeof value === "object" && depth < 3) {
          for (const descriptor of Object.values(Object.getOwnPropertyDescriptors(value)).slice(0, 50)) {
            if (Object.hasOwn(descriptor, "value")) visit(descriptor.value, depth + 1);
          }
        }
      };
      visit(read("tag"), 0);
      const tagUuids = [...uuids].slice(0, 50);
      visit(read("data"), 0);
      const shape = { title: { type: title === null ? "null" : typeof title } };
      if (typeof title === "string") shape.title.length = title.length;
      for (const key of Object.keys(descriptors)) {
        if (!keys.has(key)) continue;
        const value = read(key);
        const type = value === null ? "null" : Array.isArray(value) ? "array" : typeof value;
        shape[key] = { type };
        if (typeof value === "string" || Array.isArray(value)) shape[key].length = value.length;
      }
      globalThis.__snapNotifyBinding(JSON.stringify({
        hook, title: typeof title === "string" ? title.slice(0, 512) : null,
        body: typeof body === "string" ? body.slice(0, 512) : null,
        uuids: [...uuids].slice(0, 50), tagUuids, shape
      }));
    } catch {
      try { globalThis.__snapNotifyBinding('{"kind":"hook-error"}'); } catch {}
    }
  }

  if (typeof globalThis.document !== "undefined" && typeof globalThis.Notification === "function") {
    const Original = globalThis.Notification;
    globalThis.Notification = new Proxy(Original, {
      construct(target, args, newTarget) {
        report("page-notification", args[0], args[1]);
        return Reflect.construct(target, args, newTarget);
      }
    });
    installed.push("page-notification");
  }
  const proto = globalThis.ServiceWorkerRegistration?.prototype ||
    (globalThis.registration && Object.getPrototypeOf(globalThis.registration));
  if (proto && typeof proto.showNotification === "function") {
    const original = proto.showNotification;
    proto.showNotification = new Proxy(original, {
      apply(target, receiver, args) {
        report(typeof globalThis.document === "undefined" ? "worker-show-notification" : "page-show-notification", args[0], args[1]);
        return Reflect.apply(target, receiver, args);
      }
    });
    installed.push(typeof globalThis.document === "undefined" ? "worker-show-notification" : "page-show-notification");
  }
  globalThis[marker] = installed;
  return installed;
}

module.exports = { hookSource: `(${installNotificationHooks.toString()})()` };

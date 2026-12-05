# Snapchat Web activity detection on macOS

Research date: 2026-11-28. This is desk research only: Snapchat Web was not opened, logged into, inspected, or tested. No detector or automation was implemented. **This is a historical document**, written before any implementation; its "insufficient information" verdict predates the experiments in [docs/FEASIBILITY.md](docs/FEASIBILITY.md) and the app described in the [README](README.md), which is the current description of what exists.

## 1. Executive summary

**Overall verdict: Insufficient information.** The browser and macOS provide plausible building blocks, but the central requirement—reliably recognizing activity from one particular contact across event types—is not established. Snapchat documents Web Chats, Calls, Snaps, and notifications for incoming Chats and Calls, but the sources examined do not specify notification payloads, stable contact identifiers, DOM structure, event coverage, or background delivery. A notification occurring does **not** establish that its sender is exposed.

The best candidate for future investigation is **Google Chrome on macOS 15**, with a dedicated logged-in profile and a narrowly scoped extension observing the Snapchat Web DOM, plus a native companion for health monitoring and eventual automation. This is a conditional architecture, not proof that the required data exists. The Web UI may expose a contact name and event state, but it may also omit, aggregate, delay, or hide them.

**Decision gate:** Before building a permanent monitor, manually inspect a controlled set of events from the target and a second contact. If the page cannot reliably expose an unambiguous identity and an event transition for the needed cases, do not claim a reliable detector or attempt to infer private activity.

## 2. Technical feasibility assessment

| Evidence level | Finding |
|---|---|
| **Confirmed, platform** | A Chrome extension content script can read a permitted page's DOM and send messages; `MutationObserver` can report DOM changes. Native messaging connects an extension to a locally registered native host. macOS Shortcuts has a command-line runner. [C1, C2, C4, A1] |
| **Confirmed, Snapchat documentation** | Snapchat describes calling, chatting, and taking Snaps on the Web, and troubleshooting browser notifications for incoming Chats and Calls. It lists current Chrome, Edge and Safari; only one computer can be logged into Snapchat Web at a time. This does not establish incoming Snap behavior, missed-call representation, sender fields, or reliable notification delivery. [S1, S2] |
| **Demonstrated by a project** | SnapEnhance Web publishes a Snapchat Web userscript and extension with page customization features. This demonstrates that third-party page modification has been attempted, **not** that contact-specific activity monitoring works today. [P1] |
| **Theoretical** | A page row or notification that exposes a unique contact identity and a recognizable state transition could be monitored and classified. A developer-tools protocol can inspect page/network activity. Neither provides data Snapchat does not expose. |
| **Unknown** | Actual per-event sender fields, unique identifiers, DOM updates while hidden, missed calls, messages without notifications, durable event IDs, and completeness after disconnect/restart are unverified. |

No public, documented, supported Snapchat Web contact-activity subscription was identified in the sources reviewed. This is not a proof that none exists. Do not rely on undocumented internal network schemas or assume an official Snapchat developer API grants access to personal chat activity.

## 3. Comparison of detection methods

Background and persistence entries describe general platform behavior, **not confirmed Snapchat behavior on Sequoia**. Refresh destroys page-bound observers; restart destroys the running page and observers. A persistent installation can set them up again, but does not recover events by itself.

| Method | How and contact/type potential | Minimized/background | Refresh / browser restart | Reliability and macOS 15 assessment |
|---|---|---|---|---|
| **DOM + MutationObserver in extension** | A content script observes additions, text and attribute changes in a relevant conversation list or call UI. Match the target only if a sufficiently specific identifier and event state are actually exposed together. Distinguish types only if visible fields do so. [C1, C2] | May run while hidden; timers may be throttled and page can be frozen or discarded. No guarantee Snapchat updates a hidden page. | Declarative injection can recreate the observer on page load; installed extension persists across restart, but needs the tab and authenticated session restored. | Best candidate; vulnerable to UI changes, virtualization, localization, aggregation, ambiguous identities and missed transitions. General Chrome APIs run on macOS; Snapchat behavior is unverified. |
| **Manual DevTools / injected JS** | Inspect the live DOM and perform read-only investigation of what the page displays; same sender/type limitations as DOM. | Subject to page lifecycle. | Manual console observers disappear on reload; must be reattached/recreated after restart. | Useful for discovery, not unattended operation. Do not assume observed strings or selectors are stable. |
| **Chrome DevTools Protocol (CDP) / extension debugger** | Attach to a tab to inspect DOM, runtime and network events; extension debugger needs permission and is restricted to allowed CDP domains. [C5] Sender/type only if exposed and intelligible; binary, encrypted, compressed, or undocumented payloads may not be usable. | May attach to a background tab, but page lifecycle and disconnects still apply. | Reconnect/re-attach after tab/browser loss; scripts need reinstallation. | More intrusive and fragile than DOM; useful for limited troubleshooting, not the primary design. Protect debugging access: Chrome 136+ requires a non-default user-data directory for remote-debugging switches. [C6] Do not bypass these protections or decode private protocols to evade controls. |
| **Browser notification APIs** | Snapchat's own web notification can contain a title/body or be generated in a service worker, but actual content is unknown. A page-context hook on a window constructor would miss service-worker notifications and events suppressed or never sent. [S2, W1] Chrome's `chrome.notifications` manages the **extension's own** notifications, not a feed of other sites' notifications. [C7] | The site/browser may show a notification when the tab is hidden, subject to permission and site delivery; delivery and sender identity remain unknown. | Page hooks do not survive reload/restart without reinjection; service-worker paths are separate. Browser/site permissions may persist. | Not a reliable general notification listener. Do not assume the extension can subscribe to Snapchat's notifications. |
| **macOS Notification Center UI** | Accessibility could inspect what the UI exposes, if permitted; a sender/type can only be read if visible and not redacted or grouped. Apple's public `UNUserNotificationCenter` is for the calling app or extension, not a documented cross-app notification stream. [A2] | A banner may appear in the background, but Focus, permissions, preview settings, grouping, and timing can change visibility. | UI observer/process must reconnect; notification history is not an authoritative event log. | Fragile, privacy-sensitive fallback; no documented supported universal listener found. Do not use private databases or bypass access controls. |
| **AppleScript / Accessibility of browser UI** | With user-granted accessibility/automation permissions, inspect exposed UI elements or automate visible UI; identity and event type depend on accessible content. | Minimized/hidden elements may be unavailable or stale; exact behavior unknown. | External process can persist, but must rediscover UI and handle restarts. | More brittle than DOM; permission prompts, layout, focus, privacy and possible read-receipt side effects make it a last resort. |
| **Title, badge, sound, or pixel/OCR monitoring** | Observe visible changes or audio; may indicate general activity but cannot establish a sender or type unless text or context is sufficiently specific. | Title/badge may update while hidden; screen/OCR cannot observe an invisible UI; behavior is unverified. | Reattach and re-baseline; no complete replay. | Supplementary diagnostics at most, not an authoritative trigger. Screen recording/accessibility permissions may be required. |

Content scripts operate in an **isolated JavaScript world**: they can see the shared DOM but not directly read the page's private JavaScript variables. An injection in the page world, if ever investigated, is a separate, more fragile and sensitive technique—not a means of obtaining events that the page never receives. [C1]

## 4. Browser comparison and recommendation

| Browser | Assessment |
|---|---|
| **Google Chrome — recommended** | Explicitly listed by Snapchat. Documented content scripts, extension messaging, native messaging, debugging APIs, profiles and lifecycle behavior give the clearest path to a maintained design. [S1, C1, C4, C5] Background lifecycle still limits reliability. |
| **Safari** | Also listed by Snapchat. Safari Web Extensions use familiar web-extension technologies but are packaged as app extensions for normal distribution and have their own API compatibility and lifecycle details. Verify the precise APIs on the installed Safari/Sequoia version; do not assume CDP or Chrome native-host behavior is identical. [S1, A3] |
| **Arc** | Chromium-based, so many extension concepts may apply; Snapchat does not name Arc in the cited supported-browser list. Arc-specific sleeping, restoration, extension and debugging behavior was not verified. Do not assume Chrome parity. |
| **Chromium** | Shares much of Chrome's extension and debugging architecture, and Chrome documents a distinct native-host location for Chromium. Snapchat does not name it in its cited list; actual compatibility, distribution/update practices, and persistent login need verification. [C4, S1] |

A **dedicated Chrome profile** separates this account and extension permissions from everyday browsing and makes restoration and diagnosis easier; it does not prevent Snapchat session expiration. A separate **user-data directory** is distinct from merely selecting another profile and is required by Chrome's remote-debugging restriction when that feature is used. Debugging is not required for the proposed normal extension design. Protect the profile as account access, not as a credential export. [C6]

## 5. Contact identification feasibility

There is **no verified sender identifier** for any incoming Snapchat Web event in the sources examined. Check separately for notification title/body, the conversation row, an accessible label, an authenticated profile link or other site-exposed identifier. Prefer a genuinely stable, site-presented unique identifier if one is observed; do not assume it exists or extract credentials. A display name alone is not a reliable unique key: names can change or collide, groups can obscure the actual sender, and an event may identify a conversation rather than its author.

Bind a user-selected contact only after verifying the mapping, and refuse to trigger on ambiguous identity, missing context, group attribution, or unrecognized UI. Separate **sender**, **conversation**, and **event type** in any eventual data model. Test negative cases using a different contact and matching/similar names. If only a generic notification or unread count is exposed, contact-specific detection is not supported by that signal.

## 6. Detection capabilities by event type

| Event | What is documented | Sender / type / coverage verdict |
|---|---|---|
| Notification from specified person | Web notification settings exist for incoming Chats and Calls. [S2] | **Unknown:** sender may be absent, redacted, grouped or represented only in another UI; notification presence alone is insufficient. |
| Incoming Snap | Snapchat describes taking a Snap on Web. [S1] | **Unknown:** this does not prove receipt notification, incoming state, identifiable sender or distinction from Chat. |
| Incoming Chat | Web Chat and incoming Chat notifications are documented. [S1, S2] | **Unknown:** whether the notification or a live conversation row identifies the author, and whether every incoming Chat changes it. |
| Missed call | Web Calls and incoming Call notifications are documented. [S1, S2] | **Unknown:** an incoming call is not a missed call; a post-call state, caller identity and persistence have not been established. |
| Other non-notification activity | No general contact-activity feed was documented in this research. | **Unknown / not guaranteed:** typing, read state, stories and other interactions may never be delivered or rendered in the Web UI. Do not claim complete coverage. |

In particular, an unread badge or a changed conversation row may indicate state rather than a unique event. Repeated messages can collapse into the same state; an initial unread state is not evidence that a new event just arrived.

## 7. Background operation and persistence

- **Page state:** A minimized window is not the same as a live, updating page. Background scheduling, tab freezing/discarding, browser crashes, network loss and site behavior can delay or eliminate observable transitions. Chrome documents page lifecycle states; no source establishes Snapchat-specific behavior. [C8]
- **Machine state:** A sleeping or powered-off Mac cannot continuously execute a local observer. Plan for power, network, user login and wake/reconnect; screen lock, Focus, user-session availability and lid-closed operation must be verified separately. Notification permission and site/browser notification settings affect notification-based signals, not necessarily DOM updates.
- **Refresh:** A declarative content script can reinject on navigation and reestablish the observer. Re-read state on initialization and report an observation gap; do not automatically treat all existing unread items as new.
- **Browser restart:** Extension installation and profile data may persist, but the browser, correct profile, tab and authenticated page must all return. Session restore, login persistence and reinjection are not guaranteed. Manual reauthentication may be necessary. A per-user launch agent or app login item could supervise a native companion; it cannot guarantee a browser tab or Snapchat session is healthy.
- **Extension lifecycle:** Manifest V3 service workers can be stopped after inactivity and reawakened for events; globals are lost. Store necessary state durably, handle reconnects, and report degraded/offline status. [C3] Native messaging hosts are started by Chrome; the host and extension must handle disconnections. [C4]
- **Recovery and duplicates:** A local checkpoint helps avoid re-triggering known observations, but cannot reconstruct unseen events unless Snapchat exposes reliable history and identifiers. State changes may be coalesced or replayed; exactly-once and lossless delivery are not established. Record unknown gaps rather than report success.

## 8. Existing open-source projects and documentation

- [SnapEnhance Web](https://github.com/SnapEnhance/web) — a Snapchat Web userscript and extension with page customization features. The README lists features unrelated to the requested monitor, including modifications of privacy-related behavior; **do not install or reuse those features**. It is evidence of an attempted integration, not evidence of present-day compatibility, a sender detector, or safe/authorized use. Maintenance and license suitability require separate review. [P1]
- [Chrome content scripts](https://developer.chrome.com/docs/extensions/develop/concepts/content-scripts), [extension lifecycle](https://developer.chrome.com/docs/extensions/develop/concepts/service-workers/lifecycle), and [native messaging](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging) describe the supported building blocks.
- [Snapchat Web support](https://help.snapchat.com/hc/en-us/articles/7121575005332-How-to-Call-Snap-and-Chat-from-Snapchat-for-Web) and [notification support](https://help.snapchat.com/hc/en-gb/articles/8155171732500-I-m-having-trouble-with-browser-notifications-on-Snapchat-for-Web) describe user-facing features, not an event API.

No open-source project was verified to provide reliable contact-specific detection across the requested event types. Avoid treating repository existence, stars, or historical code as evidence of ongoing functionality.

## 9. Recommended future application architecture

**Conditional on the decision gate:** Chrome with a dedicated persistent profile and a single Web tab → minimally privileged, site-scoped extension content script → extension service worker → Chrome native messaging host → local companion process → explicitly configured Shortcut **or** script. A small optional macOS UI can expose status, target selection and manual recovery; it is not required for detection.

The content script would observe only validated UI fields, classify a transition with contact and event type where the evidence supports it, and send minimal structured metadata—not message text or credentials. The service worker validates origin/schema and persists deduplication state. The native host accepts only the configured extension origin, validates all input, and reports errors. The companion should expose healthy, logged-out, disconnected, unsupported-layout and observation-gap states, with bounded retry and a user-visible manual-login path.

For future integration, Apple documents `shortcuts run` for invoking a named shortcut and reporting success/error; prompts can block unattended execution. [A1] A native process can alternatively launch a user-configured `.sh` via a fixed executable and argument list, with permissions, exit status, timeout and output handling. Never interpolate page text into a shell command; whitelist the configured action and treat all browser-provided data as untrusted. Do not execute arbitrary commands supplied by the page. These are design options only; no integration is implemented.

Use the user's own authenticated account and normal browser permissions. Review Snapchat's current terms and applicable privacy expectations before any extension or automation; third-party modification may carry account or policy risks. Do not bypass authentication, access another account, circumvent security controls, suppress read receipts, or use undocumented endpoints as a workaround for missing UI data.

## 10. Known limitations and unanswered questions

1. What, if anything, does the current Web UI expose for each event's sender, conversation, kind, timestamp and stable event ID?
2. Are incoming Snap and missed-call states visible at all, and is their representation distinguishable from a generic unread state?
3. Do repeated events for the same contact cause distinct observable changes, or are they collapsed?
4. Which events arrive while the tab is hidden, minimized, frozen, discarded, offline, after a wake or after login expiry? Can any be recovered without opening content?
5. Are displayed names unique, stable, localized, editable, or shared by multiple contacts? Can a group event be attributed to an individual?
6. Are notifications sender-bearing under the user's actual preview settings, and does the site use a page or service worker to produce them? This is independent of DOM visibility.
7. Can restoring the profile and tab resume without unwanted account logouts, UI navigation, or read receipts? Snapchat limits Web login to one computer. [S1]
8. What monitoring latency, missed-event rate and duplicate rate are acceptable? No reliability guarantee or measured threshold is established.

## 11. Recommended next steps for the implementation phase

1. Agree on the permitted event categories and the acceptable false-positive, missed-event, latency and privacy limits. Review Snapchat's current rules before experimentation.
2. With the account owner's consent and a cooperating second contact, manually observe Chrome's normal UI and browser DevTools for target and non-target Chat, Snap, incoming call and missed call. Record **only** minimal, non-sensitive evidence: where identity and event type appear, whether unique, and whether visible without opening a conversation. Do not log message bodies, tokens, cookies or network payloads.
3. Repeat with multiple events, similar names, groups, notifications disabled, hidden/minimized tabs, refresh, browser restart, logout/relogin, network interruption, sleep and wake. Compare against a separately recorded ground truth and record missed/duplicate/ambiguous events and observation gaps. Do not infer hidden activity from absent UI.
4. Go/no-go: proceed only for event types with reproducible contact identification and measurable performance meeting agreed thresholds. If identification is missing or events collapse, explicitly narrow scope or stop; a background process cannot recover an unexposed event.
5. Only after a successful gate, build the least-privileged extension and companion, with health reporting, safe deduplication, user-controlled automation, and regression checks against site/browser updates.

## 12. Sources

- **S1** Snapchat, [How to Call, Snap, and Chat from Snapchat for Web](https://help.snapchat.com/hc/en-us/articles/7121575005332-How-to-Call-Snap-and-Chat-from-Snapchat-for-Web).
- **S2** Snapchat, [Browser notifications on Snapchat for Web](https://help.snapchat.com/hc/en-gb/articles/8155171732500-I-m-having-trouble-with-browser-notifications-on-Snapchat-for-Web).
- **C1** Chrome, [Content scripts](https://developer.chrome.com/docs/extensions/develop/concepts/content-scripts).
- **C2** MDN, [MutationObserver](https://developer.mozilla.org/en-US/docs/Web/API/MutationObserver).
- **C3** Chrome, [Extension service worker lifecycle](https://developer.chrome.com/docs/extensions/develop/concepts/service-workers/lifecycle).
- **C4** Chrome, [Native messaging](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging).
- **C5** Chrome, [chrome.debugger](https://developer.chrome.com/docs/extensions/reference/api/debugger).
- **C6** Chrome, [Changes to remote debugging switches](https://developer.chrome.com/blog/remote-debugging-port).
- **C7** Chrome, [chrome.notifications](https://developer.chrome.com/docs/extensions/reference/api/notifications).
- **C8** Chrome, [Page Lifecycle API](https://developer.chrome.com/docs/web-platform/page-lifecycle-api).
- **W1** MDN, [ServiceWorkerRegistration.showNotification](https://developer.mozilla.org/en-US/docs/Web/API/ServiceWorkerRegistration/showNotification).
- **A1** Apple, [Run shortcuts from the command line](https://support.apple.com/guide/shortcuts-mac/run-shortcuts-from-the-command-line-apd455c82f02/mac).
- **A2** Apple, [UNUserNotificationCenter](https://developer.apple.com/documentation/usernotifications/unusernotificationcenter).
- **A3** Apple, [Safari web extensions](https://developer.apple.com/documentation/safariservices/safari-web-extensions).
- **P1** [SnapEnhance Web repository](https://github.com/SnapEnhance/web).

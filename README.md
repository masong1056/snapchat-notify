# snapchat-notify

## Read-only detection proof of concept

This Chrome extension records changes it observes in Snapchat Web's chat-list rows. It is an experiment, not a verified or complete activity detector. **It has not been tested against Snapchat by the developer.** See [feasibility and test checklist](docs/FEASIBILITY.md) and [research](RESEARCH.md).

It reads only the conversation UUID, status label, and timestamp from matching rows. It stores UUIDs for all observed conversations and locally records classified changes and monitor health. It does not read names or open conversations, run actions, or transmit data. By default unknown status labels are discarded and recorded only as `unrecognized`.

### Load the extension

1. In Chrome, create or select the dedicated **Snap Test** profile. Keep it separate from everyday browsing.
2. Open `chrome://extensions` in that profile, enable **Developer mode**, select **Load unpacked**, and choose the `extension` folder inside this checkout.
3. In that profile, open `https://www.snapchat.com/web` and sign in yourself if necessary. After loading or reloading the extension, reload the Snapchat page with **Cmd+R** so the content script is injected. Keep Snapchat in a dedicated, unminimized window. A covered window worked in the user's earlier manual observations; a background tab or minimized window did not update until restored.
4. Open Chrome's Extensions menu and select **Snapchat Chat List Monitor**. The popup shows the loaded extension version, observed conversation UUIDs and the latest 50 records. Check the version after reloading the extension, then reload the Snapchat page as described above. The extension requires access to `www.snapchat.com` because Chrome host permissions are origin-wide; its content script additionally restricts operation to the `/web` path.
5. To identify your target, use the UUID already identified in your own controlled testing, or manually inspect the desired chat-list row in Chrome DevTools and find the UUID in its `aria-labelledby` `title-...` / `status-...` IDs. Do not open the conversation. Copy only the UUID, enter it in the popup, and select **Save target**. An empty field unsets it. Changing the target affects future records only.
6. With a cooperating contact, generate controlled activity without opening conversations. Select **Reload records** in the popup to re-read the stored log; this does not reload the Snapchat page. Use **Export JSON** or **Export CSV** to save the complete retained local log to your usual Chrome download location. The export can contain contact UUIDs and activity times; handle it as private. **Clear log** deletes stored event and health records only after confirmation; target and observed UUIDs remain, and new records may appear immediately.

On each page load, the first observation of each row is a baseline, not an event. New rows first seen later are also baselined, so their first activity can be missed. Changes to unread states can be coalesced; events are observations, not message counts. A `snap` or `chat` inferred from a combined status is explicitly marked `inferred`. Each event indicates whether the normalized status, datetime, or both changed. Unknown status text is not stored by default; an ephemeral keyed fingerprint permits detecting changes between unknown labels and is never logged. Each observed status transition gets a random deduplication token, so separate transitions with an unchanged timestamp are not collapsed; unchanged re-scans emit nothing.

Returning from a calling or unrecognized state to the exact previous status and timestamp records `state-restored` health, not a new activity event. A missing timestamp during ringing is treated as unchanged or unknown.

**Optional diagnostics:** the popup can enable local storage of the first 40 characters of unrecognized status labels. Labels may contain message previews: leave this off unless you accept that risk. Turning it off deletes diagnostic text from retained records; previously exported files are not changed.

The local log persists across Snapchat page reloads and Chrome restarts. It retains the most recent 2,000 health and event records; deduplication only covers event keys still in that window. A reload retakes the row baseline but does not clear the log or replay missed activity. Clearing the log also clears its retained deduplication keys. If Chrome reports an extension error or the popup shows a storage error, monitoring may be incomplete.

### Run the unit tests

With Node.js installed, open Terminal, change to the root directory of this checkout, and run:

```sh
node --test tests/*.test.js
```

This runs the local built-in Node test runner; it does not open Snapchat or contact the network. The unit tests do not establish that the current Snapchat page works with this extension.

## Experimental notification watcher

This is a **separate, unverified experiment**; the developer has not run it against Snapchat. It watches notification API calls using Chrome's debugging protocol and records attempts, not proof that a notification was displayed or delivered. It does not navigate, click, open conversations, execute actions, or send messages. It cannot catch events that do not pass through the hooked JavaScript APIs, occurred before attachment, or happened during a disconnect.

**Security:** A Chrome debugging port lets any local process control that browser and access the signed-in profile. The helper connects only to `127.0.0.1:9222` and rejects a different browser WebSocket host; use only the dedicated `~/SnapChrome` profile on a trusted Mac. Closing that dedicated Chrome process closes the port. Never expose or forward the port to a network. The launch script starts a real Chrome browser and opens Snapchat; run it yourself, not as part of the tests.

### Setup and run on the Pro

Run these commands from the root of this repository. Terminal windows must remain open while the experiment runs.

1. Update the branch and check Node.js. The helper requires **Node.js 22.4 or newer**, with the built-in WebSocket; no dependencies need installation.

   ```sh
   git fetch origin
   git switch masong1056-snapchat-web-research
   git pull --ff-only
   node --version
   ```

2. Create the local, gitignored configuration and open it for editing:

   ```sh
   cp -n helper/config.example.json helper/config.json
   chmod 600 helper/config.json
   open -e helper/config.json
   ```

   The copy command leaves an existing config alone. Set `targetUuid` to the target conversation UUID from your own testing and optionally set `targetName` to the exact notification title for that person. At least one must be set. Save the JSON and close the editor. The display name remains in this local config; it is not included in the normal log.

3. In the first Terminal window, start the dedicated Chrome profile:

   ```sh
   sh scripts/start-snap-chrome.sh
   ```

   Sign in to Snapchat yourself and allow notifications if needed. If that dedicated profile is already running, close its Chrome process first and restart it with this command so the debugging flags take effect. Chrome 136 and newer require a non-default user-data directory for remote debugging. Do not copy credentials or use another person's account.

4. In a second Terminal window, from the same repository root, start the watcher in shape-only discovery mode:

   ```sh
   node helper/cli.js watch --discovery
   ```

   Leave it running. It reconnects after Chrome restarts. Look for `cdp-connected`, `target-attached`, and `hook-installed` records; `hook-unavailable` or `hook-install-failed` means the intended observation point was not installed. Discovery records only allowed option key names, types and lengths, not their values.

5. In a third Terminal window, from the same repository root, follow the local records:

   ```sh
   node helper/cli.js tail --follow
   ```

   With a cooperating contact, send a Chat, a Snap and a call, including another Chat while the row already shows `New Chats and Snaps`. Compare the displayed event types, `is_target`, `identity_basis`, and `hook` with your own ground truth. Test a non-target contact too. Press Ctrl+C in each Terminal window to stop its process.

6. To export the retained JSONL log without overwriting an existing file, run from the repository root:

   ```sh
   node helper/cli.js export "$HOME/Desktop/snap-notification-events.jsonl"
   ```

The normal log is append-only at `helper/data/events.jsonl`; it is gitignored and contains no notification titles, bodies, or contact names. Contact matching first looks for UUID-shaped values in notification `tag`/`data`; those values have **not** been verified as conversation IDs. Only when no UUID candidate is available does it compare the configured display name in memory. Name collisions and unrelated UUIDs can cause incorrect or unconfirmed matches; `is_target: false` includes unconfirmed identity.

For exceptional troubleshooting only, `node helper/cli.js watch --discovery --raw` explicitly opts into storing notification title and body (up to 512 characters each) in the separate gitignored `helper/data/raw.jsonl`. **These may include names and message previews.** Stop the watcher first, then run `node helper/cli.js purge-raw` from the repository root to delete that file. Exported copies or backups are not removed. Keep the local config, logs and exports private.

The watcher uses target discovery and explicit flattened attachment to Snapchat page/service-worker URLs. CDP's auto-attach filter has no URL restriction, so blanket auto-attach is deliberately not used. A target can navigate between checks; the watcher rechecks and detaches on observed navigation, and injected code independently checks the origin, but this is not an atomic security boundary. Do not use the debugging profile for unrelated browsing.

Run both offline test sets from the repository root with:

```sh
node --test tests/*.test.js helper/tests/*.test.js
```


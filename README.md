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


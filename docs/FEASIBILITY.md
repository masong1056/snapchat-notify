# Detection proof-of-concept feasibility

## Observed by the user before this proof of concept

In the user's controlled manual test with two alternate senders, each conversation row had matching `title-<UUID>` and `status-<UUID>` references in `aria-labelledby`, and a `time[datetime]`. The UUID differed per conversation and stayed the same across a page refresh and full Chrome relaunch while still logged in. The observed status labels were `New Chat`, `New Snap`, `New chats and snaps`, `Calling`, `Missed call`, and `Received`. A viewed missed call still displayed `Missed call`.

A second Chat while one was unread refreshed the label and timestamp rather than producing a separately countable entry. A Snap added to an unread Chat produced the combined label. **Observed once:** the combined label was exactly `New Chats and Snaps`, and after another Chat arrived both that label and the row's `datetime` remained unchanged. In that situation, the additional Chat cannot be detected from those fields. A dedicated unminimized window continued to update when covered by other applications. A background tab and a minimized window did not update until restored. Notification titles showed sender display names with activity-specific bodies, but those notifications are not a supported cross-site extension input for this proof of concept.

These are account-specific user observations, not guarantees. They predate this extension and do not verify its operation.

## Untested and limitations

The extension has not been tested on the live site. Behavior on another Space, screen lock, display sleep, machine sleep, wake, disconnection, authentication expiry, other browsers, changed site layouts, group conversations, and all other event types remains untested. Page visibility events do not prove delivery, and a covered window may report visible even when the display is asleep.

The monitor samples UI state, not an event stream: a first-seen row is baselined without an event; quick transitions, unloaded or virtualized rows, repeated same-timestamp updates, unread aggregation, and activity during outages can be lost. `observed-label` means only that a known label was observed, not that sender or event type is independently verified. `inferred` on a combined state is a weaker interpretation; `unrecognized` has no retained label text. An ephemeral page-specific keyed fingerprint is used only in memory to compare unknown labels; the stored event has an unrelated random token in its deduplication key. `status_changed` describes a change in normalized status, including between different unknown labels; case/whitespace and singular/plural variants of the same recognized status do not count as a change. `datetime_changed` describes a timestamp change. `Received` is classified as `viewed` based on the user's observation, not proof of who viewed what. UUID identifies the conversation, which does not by itself prove the sender in a group.

The page can reload or disappear without an explicit final health message. A service-worker startup logs a possible gap, not proof that one happened; hidden/visible transitions also flag possible gaps. Worker suspension alone does not necessarily mean page observation stopped. If saving an observation fails, the extension reports a delivery gap when communication resumes and baselines again; the lost observation cannot be recovered. Local retention is limited to 2,000 records, including health, so old deduplication keys eventually expire. Export regularly if longer comparison is needed.

## Controlled test checklist

1. In the dedicated Snap Test profile, load the unpacked extension, sign in personally, select the target conversation UUID, and keep the Snapchat window unminimized. Do not open conversations during the run.
2. Independently record ground truth with a cooperating target and a non-target sender: time, intended sender, and Chat, Snap, call, missed call or other activity. Do not record message bodies. Compare the exported JSON/CSV: count expected and detected observations, missed cases, duplicate cases, false positives (`is_target` on a non-target UUID), wrong classifications, ambiguous cases and latency. Define acceptable rates before deciding whether to rely on it.
3. Test consecutive unread Chats and Chat-then-Snap / Snap-then-Chat. Verify whether timestamps change, what combined-state inference reports, and whether counts collapse. Treat a missed call and an incoming call as different cases.
4. Compare a covered but unminimized window with a background tab and minimized window. Note visibility health records and delayed or absent events; do not assume hidden activity was delivered.
5. Repeat after page refresh and full Chrome restart while logged in. Confirm existing rows baseline without spurious events, new changes are observed, target configuration persists, and any gap is recorded where detectable. Verify no event is claimed for activity that occurred entirely while the monitor was unavailable.
6. Separately test another Space, screen lock, display sleep, machine sleep/wake, network interruption, and login expiry. These are currently unknown; record observation gaps and recovery rather than assuming coverage.
7. Test a new conversation row, same/similar names, and a group if relevant. Confirm UUID mapping and ensure that conversation identity is not mistaken for individual sender identity. Stop or narrow the scope if identity or accuracy is insufficient.

No automation, native companion, SQLite history, or shell/Shortcut execution is included in this phase.

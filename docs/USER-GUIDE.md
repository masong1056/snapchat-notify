# User guide

## Everyday use

The app controls an already configured watcher and its two owned LaunchAgents; it does not install them. See [fresh setup and transfer](TRANSFER.md). Closing the app leaves monitoring running. Agents run only in a logged-in macOS GUI session; no component prevents sleep.

**Simple** is the default, including for existing installs. Overview shows recent monitoring checks, selected people, activity and Shortcut result, plus Start, Stop, Restart and Open Snapchat Web. People and basic settings are available. **Advanced** adds Activity, Diagnostics, migration, runtime updates, recovery and detailed settings. Switch modes using the sidebar selector; this changes presentation only and retains unapplied edits. If a section is unavailable in the new mode, Overview is selected.

Warnings and recovery remain visible in Simple. **Review in Advanced** opens the relevant screen; pending recovery also offers a direct recovery action. Discovery's active indicator and expiry appear in both modes. Status cannot verify Snapchat sign-in or delivery.

In the Navigate menu, Command-R refreshes, Command-Shift-S selects Simple, and Command-Shift-A selects Advanced; Command-1 through Command-5 open Overview, People, Settings, Activity and Diagnostics. Activity and Diagnostics switch to Advanced when necessary. About Snapchat Notify shows the version/build and notes the ad-hoc signature.

## People and settings

Nickname the current target in People, or explicitly enable discovery for 10 minutes, one hour or 24 hours. Discovery expires even if the app closes and can be stopped early. It may miss notifications. It observes titles and UUID candidates locally; target matching uses the existing candidate match, while non-target discovery needs one candidate in the notification tag. These are **not verified person IDs**, and groups can be ambiguous. Multiple names or candidates are flagged; duplicates receive numbered display labels. The command-line `watch --discovery` shape diagnostic is separate and does not enable name discovery.

In Settings, add up to 10 observed people, confirm each conversation signal, and turn them on or off or remove them. Advanced also allows adding a UUID candidate manually. All selected people share the same Shortcut, script and event filters; there are no per-person actions. A notification matching multiple watched candidates is treated as ambiguous and does not trigger an action. Cooldowns are per person and activity type; duplicate events are still suppressed globally. A name-only legacy target must be removed and re-added from observed people before changing the list.

Review and apply the changes. Apply validates the configuration, makes a private backup, and restarts the watcher; activity can be missed during the restart. Failure attempts rollback. Settings reject external changes rather than overwrite them. Discovery itself does not restart the watcher. Existing single-target configurations continue to work until you change the list. Update an existing managed runtime before applying a list change; older backends reject the new format. A downgrade after migration requires an explicit, reviewed recovery of the previous configuration; do not silently discard people. See [privacy](PRIVACY.md) for retention and forgetting.

**Shortcut input** is off until you select one or more details in Settings and review and apply the change. The app sends only the selected notification title, activity type, and/or observation time to the configured Shortcut as JSON text; message text is never included. A title can be missing or may not identify a person. Your Shortcut controls how it uses or stores the input. Existing history and separately enabled discovery or raw capture retain data according to their own settings. The input is not sent to scripts or during dry runs.

In Shortcuts, accept text input, add **Get Dictionary from Input**, then use **Get Dictionary Value** with the keys `sender`, `activity`, and/or `time`. Handle an absent `sender` and use the values in a Text or notification action. The time is an ISO 8601 timestamp. This input flow has not yet been verified on macOS 15. Update an existing managed runtime before applying these settings; replacing the app alone is not enough.

Start and Stop load or unload the two owned agents; Stop leaves their plists installed for the next login. Restart restarts both and may miss activity. Open Snapchat Web uses the existing dedicated browser only if its loopback endpoint and profile can be verified. No app control installs agents or creates a second supervisor.

## Migration and updates

In Advanced Diagnostics, **Move to managed runtime** explicitly copies a healthy existing checkout setup to `~/Library/Application Support/SnapchatNotify`. Review the preview and back up the source and both SQLite databases first. The original checkout stays in place. The app backs up ownership files, replaces and restarts the same two agents, and checks recovery. The transition can miss activity.

Replacing the app does not update an already managed runtime. If Diagnostics reports a different runtime and an update is desired, first take private SQLite-consistent backups, then use **Preview runtime update**, review files and schemas, and confirm. The updater retains private runtime, agent and database backups, stops both agents, swaps and checks the runtime, and attempts rollback on failure. When a schema changes, rollback restores the relevant database backup; later records are not merged. An interrupted migration or update blocks controls and offers its recovery action. Do not start another watcher while recovering. See [troubleshooting](TROUBLESHOOTING.md) and the [detailed reference](REFERENCE.md).

## Limits

The watcher sees notification API calls, not all Snapchat activity. `signed_in` is always unknown; a healthy status does not prove sign-in, delivery or correct identity. No alerts can be sent while the Mac or watcher is down, and no component prevents sleep. Chrome, network, Snapchat changes and watcher restarts can cause gaps; gap start times are approximate. A logged-in GUI session is required. Test independently with a cooperating contact; do not rely on this for consequential actions.

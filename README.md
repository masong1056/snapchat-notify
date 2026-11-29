# Snapchat Notify

An experimental macOS 15+ interface for a locally running Snapchat Web notification watcher. It can observe activity associated with a configured target and run a Shortcut or script. It uses a dedicated Chrome profile and two user LaunchAgents; closing the app does not stop monitoring.

**Detection is not guaranteed.** Sign-in is unknown, healthy status does not prove delivery, and activity can be missed while disconnected, asleep, restarting, or logged out. A notification UUID candidate is not a verified contact ID; group conversations are out of scope.

- [User guide](docs/USER-GUIDE.md): modes, contacts, settings and recovery
- [Privacy](docs/PRIVACY.md): data read, stored, exported and deleted
- [Transfer and fresh setup](docs/TRANSFER.md): supported setup and moving private data
- [Troubleshooting](docs/TROUBLESHOOTING.md): connection, discovery and recovery
- [Detailed watcher and legacy extension reference](docs/REFERENCE.md)
- [Changelog](CHANGELOG.md), [feasibility](docs/FEASIBILITY.md), and [original research](RESEARCH.md)

To build the universal, ad-hoc-signed app, install Xcode 26 or later (needed to compile the supplied Icon Composer icon):

```sh
sh app/build-app.sh
```

The resulting `app/build/Snapchat Notify.zip` is not notarized. This app adopts an existing setup; it cannot yet configure a fresh Mac on its own. See the [transfer guide](docs/TRANSFER.md).

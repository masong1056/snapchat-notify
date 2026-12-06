import XCTest
@testable import SnapCore

final class SettingsTests: XCTestCase {
    func testRedactedExportExcludesPersonalFieldsAndUnrecognizedValues() throws {
        let (_, store) = try fixture()
        var draft = try store.load().initial
        draft.actions = [
            TriggerAction(id: "a1", label: "Private label", kind: .shortcut, shortcut: "private-shortcut", inputFields: ["sender", "private-field"]),
            TriggerAction(id: "a2", label: "Private label two", kind: .script, script: "/private/script")]
        draft.targets = [WatchedTarget(uuid: "11111111-1111-4111-8111-111111111111", displayName: "Private Person", confirmed: true)]
        draft.eventTypes = ["snap", "private-string"]
        let result = try SettingsExport.redacted(draft)
        let text = try XCTUnwrap(String(data: result, encoding: .utf8))
        for secret in ["Private Person", "11111111", "private-shortcut", "/private/script", "private-string", "private-field", "Private label"] {
            XCTAssertFalse(text.contains(secret))
        }
        let exported = try XCTUnwrap(JSONSerialization.jsonObject(with: result) as? [String: Any])
        XCTAssertEqual(exported["activityTypes"] as? [String], ["snap"])
        XCTAssertEqual(exported["shortcutInputFields"] as? [String], ["sender"])
        XCTAssertEqual(exported["shortcutActionCount"] as? Int, 1)
        XCTAssertEqual(exported["scriptActionCount"] as? Int, 1)
    }

    func testRealBackendValidatorOnTemporaryCandidates() throws {
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
        guard let node = paths.map({ "\($0)/node" }).first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("Node is not available on PATH")
        }
        let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let (_, store) = try fixture()
        try Data(#"{"targetUuid":"11111111-1111-4111-8111-111111111111"}"#.utf8).write(to: store.config)
        XCTAssertTrue(try BackendValidator().validate(node: node, checkout: checkout, candidate: store.config))
        try Data(#"{"targetUuid":"invalid"}"#.utf8).write(to: store.config)
        XCTAssertThrowsError(try BackendValidator().validate(node: node, checkout: checkout, candidate: store.config)) { error in
            XCTAssertEqual((error as? ValidationFailure)?.code, "rejected")
        }
    }

    func testSharedValidationVectors() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("helper/tests/config-vectors.json")
        let vectors = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        for vector in vectors {
            let name = try XCTUnwrap(vector["name"] as? String)
            let expected = try XCTUnwrap(vector["valid"] as? Bool)
            let input = try JSONSerialization.data(withJSONObject: XCTUnwrap(vector["config"]))
            let valid: Bool
            do { let doc = try ConfigDocument(data: input); try doc.validate(doc.initial); valid = true } catch { valid = false }
            XCTAssertEqual(valid, expected, name)
        }
    }

    func fixture() throws -> (URL, SettingsStore) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("snap-settings-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("helper/data"), withIntermediateDirectories: true)
        try Data(#"{"targetUuid":"11111111-1111-4111-8111-111111111111","custom":{"keep":"value"},"trigger":{"cooldownSeconds":42},"history":{"retentionDays":17}}"#.utf8)
            .write(to: root.appendingPathComponent("helper/config.json"))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: root.appendingPathComponent("helper/config.json").path)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return (root, SettingsStore(checkout: root))
    }

    func testRoundTripPreservesUnknownAndReportsOnlyEditedFields() throws {
        let (root, store) = try fixture()
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.config)) as? [String: Any])
        object.removeValue(forKey: "custom")
        try JSONSerialization.data(withJSONObject: object).write(to: store.config)
        let doc = try store.load()
        var draft = doc.initial
        draft.triggerCooldown = "18"
        draft.newTarget = "22222222-2222-4222-8222-222222222222"
        let changes = doc.changes(draft)
        XCTAssertEqual(changes.map(\.field), ["Trigger cooldown", "Target"])
        XCTAssertFalse(String(describing: changes).contains("22222222"))
        let output = try XCTUnwrap(JSONSerialization.jsonObject(with: doc.encoded(draft)) as? [String: Any])
        XCTAssertEqual((output["history"] as? [String: Any])?["retentionDays"] as? Int, 17)
        XCTAssertEqual(output["confirmedTargetUuid"] as? String, draft.newTarget)
        XCTAssertEqual((output["trigger"] as? [String: Any])?["cooldownSeconds"] as? Int, 18)
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("helper/config.json")), doc.original)
    }

    func testReviewDistinguishesUnchangedEditedAndInvalidDrafts() throws {
        let (_, store) = try fixture()
        try Data(#"{"targetUuid":"11111111-1111-4111-8111-111111111111"}"#.utf8).write(to: store.config)
        let document = try store.load()
        XCTAssertTrue(try document.reviewChanges(document.initial).isEmpty)
        var draft = document.initial
        draft.gap = "55"
        XCTAssertEqual(try document.reviewChanges(draft).map(\.field), ["Gap threshold"])
        draft.gap = "invalid"
        XCTAssertThrowsError(try document.reviewChanges(draft))
    }

    func testShortcutInputSettingsAreOptInAndRoundTrip() throws {
        let (_, store) = try fixture()
        try Data(#"{"targetUuid":"11111111-1111-4111-8111-111111111111"}"#.utf8).write(to: store.config)
        let document = try store.load()
        XCTAssertTrue(document.initial.actions.isEmpty)
        var draft = document.initial
        draft.actions = [TriggerAction(id: "a1", label: "Notify", kind: .shortcut, shortcut: "Notify", inputFields: ["sender", "activity"])]
        XCTAssertEqual(try document.reviewChanges(draft).map(\.field), ["Actions"])
        let output = try XCTUnwrap(JSONSerialization.jsonObject(with: document.encoded(draft)) as? [String: Any])
        let trigger = try XCTUnwrap(output["trigger"] as? [String: Any])
        let stored = try XCTUnwrap(trigger["actions"] as? [[String: Any]])
        XCTAssertEqual(stored.first?["inputFields"] as? [String], ["sender", "activity"])
        XCTAssertEqual(try ConfigDocument(data: document.encoded(draft)).initial.actions, draft.actions)
        draft.actions[0].inputFields = ["body"]
        XCTAssertThrowsError(try document.reviewChanges(draft))
        draft.actions[0].inputFields = ["sender", "activity"]
        draft.actions.append(TriggerAction(id: "a2", label: "Run it", kind: .script, script: "/tmp/run.sh", inputFields: ["time"]))
        XCTAssertThrowsError(try document.reviewChanges(draft))
    }

    func testOlderShortcutAndScriptBecomeTwoActionsAndStayUntilActionsChange() throws {
        let old = #"{"targets":[{"uuid":"11111111-1111-4111-8111-111111111111","confirmed":true}],"trigger":{"enabled":true,"dryRun":false,"shortcut":"Notify","shortcutInputFields":["sender"],"script":"/tmp/run.sh"}}"#
        let document = try ConfigDocument(data: Data(old.utf8))
        XCTAssertEqual(document.initial.actions.map(\.id), ["shortcut", "script"])
        XCTAssertEqual(document.initial.actions.map(\.kind), [.shortcut, .script])
        XCTAssertEqual(document.initial.actions[0].inputFields, ["sender"])
        XCTAssertTrue(document.initial.actions.allSatisfy { $0.person.isEmpty && $0.eventTypes == nil && $0.enabled })
        // An unrelated edit leaves the older fields exactly as they were.
        var untouched = document.initial
        untouched.gap = "90"
        let kept = try XCTUnwrap(JSONSerialization.jsonObject(with: document.encoded(untouched)) as? [String: Any])
        let keptTrigger = try XCTUnwrap(kept["trigger"] as? [String: Any])
        XCTAssertEqual(keptTrigger["shortcut"] as? String, "Notify")
        XCTAssertNil(keptTrigger["actions"])
        // Changing an action writes the new list and clears the older fields.
        var edited = document.initial
        edited.actions[1].timeoutSeconds = 5
        for index in edited.actions.indices { edited.actions[index].label = edited.actions[index].title }
        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: document.encoded(edited)) as? [String: Any])
        let trigger = try XCTUnwrap(written["trigger"] as? [String: Any])
        XCTAssertNil(trigger["shortcut"]); XCTAssertNil(trigger["script"]); XCTAssertNil(trigger["shortcutInputFields"])
        let actions = try XCTUnwrap(trigger["actions"] as? [[String: Any]])
        XCTAssertEqual(actions.count, 2)
        XCTAssertEqual(actions[1]["timeoutSeconds"] as? Int, 5)
        XCTAssertEqual(try ConfigDocument(data: document.encoded(edited)).initial.actions, edited.actions)
    }

    func testActionsAreValidatedLikeTheBackend() throws {
        let uuid = "11111111-1111-4111-8111-111111111111"
        let document = try ConfigDocument(data: Data(#"{"targets":[{"uuid":"\#(uuid)","confirmed":true}]}"#.utf8))
        func rejected(_ change: (inout TriggerAction) -> Void, _ kind: TriggerAction.Kind = .shortcut) {
            var draft = document.initial
            var action = kind == .shortcut ? TriggerAction(id: "a1", label: "One", kind: .shortcut, shortcut: "Notify")
                                           : TriggerAction(id: "a1", label: "One", kind: .script, script: "/tmp/run.sh")
            change(&action)
            draft.actions = [action]
            XCTAssertThrowsError(try document.reviewChanges(draft))
        }
        rejected({ $0.shortcut = "" })
        rejected({ $0.script = "/tmp/x" })
        rejected({ $0.script = "relative.sh" }, .script)
        rejected({ $0.shortcut = "Notify" }, .script)
        rejected({ $0.id = "Bad Id" })
        rejected({ $0.label = "" ; $0.shortcut = " " })
        rejected({ $0.eventTypes = [] })
        rejected({ $0.eventTypes = ["chat", "chat"] })
        rejected({ $0.timeoutSeconds = 0 })
        rejected({ $0.timeoutSeconds = 3601 })
        rejected({ $0.person = "22222222-2222-4222-8222-222222222222" })
        rejected({ $0.inputFields = ["activity"] }, .script)
        var ok = document.initial
        ok.actions = [TriggerAction(id: "a1", label: "One", kind: .shortcut, shortcut: "Notify", person: uuid)]
        XCTAssertNoThrow(try document.reviewChanges(ok))
        var duplicate = ok
        duplicate.actions.append(TriggerAction(id: "a1", label: "Two", kind: .script, script: "/tmp/run.sh"))
        XCTAssertThrowsError(try document.reviewChanges(duplicate))
        var tooMany = ok
        tooMany.actions = (0..<11).map { TriggerAction(id: "a\($0)", label: "A\($0)", kind: .shortcut, shortcut: "S") }
        XCTAssertThrowsError(try document.reviewChanges(tooMany))
        // Removing a person that an action still points at is refused.
        var removed = ok
        removed.targets = []
        XCTAssertThrowsError(try document.reviewChanges(removed))
        // Turning actions on needs at least one enabled action.
        var empty = document.initial
        empty.triggerEnabled = true
        XCTAssertThrowsError(try document.reviewChanges(empty))
        var disabledOnly = ok
        disabledOnly.triggerEnabled = true
        disabledOnly.actions[0].enabled = false
        XCTAssertFalse(disabledOnly.triggerEnabled)
    }

    func testReviewTextNeverShowsShortcutNamesOrScriptPaths() throws {
        let document = try ConfigDocument(data: Data(#"{"targets":[]}"#.utf8))
        var draft = document.initial
        draft.actions = [TriggerAction(id: "a1", label: "Wake lamp", kind: .shortcut, shortcut: "Secret Shortcut"),
                         TriggerAction(id: "a2", label: "Log it", kind: .script, script: "/Users/private/run.sh", inputFields: ["sender"], timeoutSeconds: 9)]
        let text = try document.reviewChanges(draft).map { $0.oldValue + $0.newValue }.joined()
        XCTAssertTrue(text.contains("Wake lamp")); XCTAssertTrue(text.contains("9s limit"))
        XCTAssertFalse(text.contains("Secret Shortcut")); XCTAssertFalse(text.contains("/Users/private"))
    }

    func testMultipleActionsPassTheRealBackendValidator() throws {
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
        guard let node = paths.map({ "\($0)/node" }).first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("Node is not available on PATH")
        }
        let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let (_, store) = try fixture()
        let uuid = "11111111-1111-4111-8111-111111111111"
        try Data(#"{"targets":[{"uuid":"\#(uuid)","confirmed":true}],"trigger":{"enabled":true,"dryRun":false,"shortcut":"Old"}}"#.utf8).write(to: store.config)
        let document = try store.load()
        var draft = document.initial
        draft.actions = [
            TriggerAction(id: "a1", label: "Lamp", kind: .shortcut, shortcut: "Lamp", person: uuid, inputFields: ["sender", "time"]),
            TriggerAction(id: "a2", label: "Log", kind: .script, script: "/bin/echo", eventTypes: ["snap"], inputFields: ["sender"], timeoutSeconds: 12)]
        try store.apply(document: document, draft: draft,
            validateBackend: { try BackendValidator().validate(node: node, checkout: checkout, candidate: $0) },
            restart: {})
        let saved = try store.load().initial
        XCTAssertEqual(saved.actions, draft.actions)
        // The backend refuses the older fields next to explicit actions, so they were cleared.
        let text = try String(contentsOf: store.config, encoding: .utf8)
        XCTAssertFalse(text.contains("\"shortcut\" : \"Old\""))
    }

    func testGuidedShortcutUsesRealSettingsValidation() throws {
        let empty = try ConfigDocument(data: Data(#"{"targets":[]}"#.utf8))
        let savedForLater = try GuidedSetupShortcut.draft(document: empty, name: "  Notify  ", freshSetup: true)
        XCTAssertEqual(savedForLater.primaryShortcut, "Notify")
        XCTAssertTrue(savedForLater.triggerEnabled)
        XCTAssertFalse(savedForLater.triggerDryRun)
        let roundTrip = try ConfigDocument(data: empty.encoded(savedForLater))
        XCTAssertEqual(roundTrip.initial.primaryShortcut, "Notify")
        XCTAssertTrue(roundTrip.initial.triggerEnabled)
        XCTAssertFalse(roundTrip.initial.triggerDryRun)

        let person = try ConfigDocument(data: Data(#"{"targets":[{"uuid":"11111111-1111-4111-8111-111111111111","displayName":"Test","confirmed":true}]}"#.utf8))
        let active = try GuidedSetupShortcut.draft(document: person, name: "Notify", freshSetup: true)
        XCTAssertTrue(active.triggerEnabled)
        XCTAssertFalse(active.triggerDryRun)
        XCTAssertTrue(try ConfigDocument(data: person.encoded(active)).initial.triggerEnabled)
        let unconfirmed = try ConfigDocument(data: Data(#"{"targets":[{"uuid":"11111111-1111-4111-8111-111111111111","confirmed":false}]}"#.utf8))
        XCTAssertTrue(try GuidedSetupShortcut.draft(document: unconfirmed, name: "Notify", freshSetup: true).triggerEnabled)
        let disabled = try ConfigDocument(data: Data(#"{"targets":[{"uuid":"11111111-1111-4111-8111-111111111111","confirmed":true,"enabled":false}]}"#.utf8))
        XCTAssertTrue(try GuidedSetupShortcut.draft(document: disabled, name: "Notify", freshSetup: true).triggerEnabled)

        let old = try ConfigDocument(data: Data(#"{"targets":[],"trigger":{"enabled":false,"dryRun":true,"script":"/tmp/action.sh"}}"#.utf8))
        let switched = try GuidedSetupShortcut.draft(document: old, name: "Other", freshSetup: false)
        XCTAssertTrue(switched.triggerEnabled)
        XCTAssertFalse(switched.triggerDryRun)
        XCTAssertFalse(switched.hasScriptAction)
        let oldActive = try ConfigDocument(data: Data(#"{"targets":[{"uuid":"11111111-1111-4111-8111-111111111111","confirmed":true}],"trigger":{"enabled":true,"dryRun":false,"script":"/tmp/action.sh"}}"#.utf8))
        let switchedActive = try GuidedSetupShortcut.draft(document: oldActive, name: "Other", freshSetup: false)
        XCTAssertTrue(switchedActive.triggerEnabled)
        XCTAssertFalse(switchedActive.triggerDryRun)
        XCTAssertFalse(switchedActive.hasScriptAction)
        XCTAssertThrowsError(try GuidedSetupShortcut.draft(document: old, name: "Other", freshSetup: true))
        XCTAssertThrowsError(try GuidedSetupShortcut.draft(document: empty, name: " ", freshSetup: true))
        XCTAssertThrowsError(try GuidedSetupShortcut.draft(document: empty, name: "Bad\nName", freshSetup: true))
    }

    func testGuidedShortcutAppliesThroughBackendValidation() throws {
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
        guard let node = paths.map({ "\($0)/node" }).first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
            throw XCTSkip("Node is not available on PATH")
        }
        let checkout = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let (_, store) = try fixture()
        for config in [#"{"targets":[]}"#, #"{"targets":[{"uuid":"11111111-1111-4111-8111-111111111111","confirmed":true}]}"#] {
            try Data(config.utf8).write(to: store.config)
            let document = try store.load()
            let draft = try GuidedSetupShortcut.draft(document: document, name: "Fixture", freshSetup: true)
            var restarted = false
            try store.apply(document: document, draft: draft,
                validateBackend: { try BackendValidator().validate(node: node, checkout: checkout, candidate: $0) },
                restart: { restarted = true })
            XCTAssertTrue(restarted)
            XCTAssertEqual(try store.load().initial.primaryShortcut, "Fixture")
            XCTAssertTrue(try store.load().initial.triggerEnabled)
            XCTAssertFalse(try store.load().initial.triggerDryRun)
        }
    }

    func testShortcutSelectionReplacesLegacyActionOnlyWhenExplicitlyChosen() throws {
        let document = try ConfigDocument(data: Data(#"{"targets":[],"trigger":{"enabled":true,"dryRun":true,"script":"/tmp/action.sh"},"monitor":{"alerts":{"enabled":true,"dryRun":false,"cooldownSeconds":42,"timeoutSeconds":8}}}"#.utf8))
        var untouched = document.initial
        untouched.gap = "55"
        let preserved = try ConfigDocument(data: document.encoded(untouched)).initial
        XCTAssertTrue(preserved.triggerDryRun)
        XCTAssertEqual(preserved.actions.map(\.script), ["/tmp/action.sh"])
        XCTAssertTrue(preserved.alertsEnabled)
        XCTAssertFalse(preserved.alertsDryRun)
        XCTAssertEqual(preserved.alertsCooldown, "42")
        XCTAssertEqual(preserved.alertsTimeout, "8")
        ShortcutAction.select("Fixture", in: &untouched)
        let selected = try ConfigDocument(data: document.encoded(untouched)).initial
        XCTAssertEqual(selected.primaryShortcut, "Fixture")
        XCTAssertTrue(selected.triggerEnabled)
        XCTAssertFalse(selected.triggerDryRun)
        XCTAssertFalse(selected.hasScriptAction)
        XCTAssertTrue(selected.alertsEnabled)
        XCTAssertEqual(selected.alertsCooldown, "42")
        ShortcutAction.select("", in: &untouched)
        XCTAssertFalse(untouched.triggerEnabled)
        XCTAssertFalse(untouched.triggerDryRun)
    }

    func testEnablingShortcutRequiresLegacyPersonConfirmation() throws {
        let legacy = try ConfigDocument(data: Data(#"{"targetUuid":"aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa","trigger":{"enabled":false}}"#.utf8))
        var draft = legacy.initial
        ShortcutAction.select("Fixture", in: &draft)
        XCTAssertThrowsError(try legacy.reviewChanges(draft)) {
            XCTAssertTrue($0.localizedDescription.contains("Confirm a person"))
        }
        let multi = try ConfigDocument(data: Data(#"{"targets":[]}"#.utf8))
        draft = multi.initial
        draft.triggerEnabled = true
        XCTAssertThrowsError(try multi.reviewChanges(draft))
    }

    func testMultiTargetMigrationPreservesLegacyUntilPeopleChange() throws {
        let (_, store) = try fixture()
        try Data(#"{"targetUuid":"11111111-1111-4111-8111-111111111111","confirmedTargetUuid":"22222222-2222-4222-8222-222222222222"}"#.utf8).write(to: store.config)
        let doc = try store.load()
        XCTAssertFalse(doc.initial.targets[0].confirmed)
        var draft = doc.initial
        draft.gap = "55"
        let unchanged = try XCTUnwrap(JSONSerialization.jsonObject(with: doc.encoded(draft)) as? [String: Any])
        XCTAssertNil(unchanged["targets"])
        XCTAssertEqual(unchanged["confirmedTargetUuid"] as? String, "22222222-2222-4222-8222-222222222222")
        draft.targets.append(WatchedTarget(uuid: "33333333-3333-4333-8333-333333333333", displayName: "Avery", confirmed: true))
        let migrated = try XCTUnwrap(JSONSerialization.jsonObject(with: doc.encoded(draft)) as? [String: Any])
        XCTAssertNil(migrated["targetUuid"])
        let targets = try XCTUnwrap(migrated["targets"] as? [[String: Any]])
        XCTAssertEqual(targets.count, 2)
        XCTAssertEqual(targets[0]["confirmed"] as? Bool, false)
        XCTAssertFalse(String(describing: doc.changes(draft)).contains("33333333"))
        draft.targets.append(WatchedTarget(uuid: "33333333-3333-4333-8333-333333333333", displayName: "Other", confirmed: true))
        XCTAssertThrowsError(try doc.reviewChanges(draft))
        draft.targets = (0..<11).map {
            WatchedTarget(uuid: String(format: "11111111-1111-4111-8111-%012d", $0), displayName: "", confirmed: true)
        }
        XCTAssertThrowsError(try doc.reviewChanges(draft))
    }

    func testMultipleObservedPeopleResolveBeforeAtomicApply() throws {
        let (_, store) = try fixture()
        try Data(#"{"targets":[]}"#.utf8).write(to: store.config)
        let doc = try store.load()
        var draft = doc.initial
        draft.targets = [
            WatchedTarget(uuid: "", displayName: "Avery", confirmed: true, handle: "aaaaaaaaaaaaaaaaaaaa"),
            WatchedTarget(uuid: "", displayName: "Blair", confirmed: true, handle: "bbbbbbbbbbbbbbbbbbbb")
        ]
        var pinned: [String] = []
        try store.applySelection(document: doc, draft: draft,
            resolve: { handle, _ in handle.hasPrefix("a") ? "11111111-1111-4111-8111-111111111111" : "22222222-2222-4222-8222-222222222222" },
            pin: { pinned.append($0) }, validateBackend: { _ in true }, restart: {})
        XCTAssertEqual(pinned.count, 2)
        XCTAssertEqual(try store.load().initial.targets.map(\.displayName), ["Avery", "Blair"])
        XCTAssertEqual(try Data(contentsOf: store.backup), doc.original)
    }

    func testManualTargetRequiresValidUUIDAndIsHiddenInReview() throws {
        let (_, store) = try fixture()
        try Data(#"{"targetUuid":"11111111-1111-4111-8111-111111111111"}"#.utf8).write(to: store.config)
        let document = try store.load()
        var draft = document.initial
        draft.newTarget = "not-a-uuid"
        XCTAssertThrowsError(try document.reviewChanges(draft))
        draft.newTarget = "ABCDEF12-3456-7890-ABCD-EF1234567890"
        let changes = try document.reviewChanges(draft)
        XCTAssertEqual(changes.map(\.field), ["Target"])
        XCTAssertFalse(String(describing: changes).contains("ABCDEF12"))
        let output = try XCTUnwrap(JSONSerialization.jsonObject(with: document.encoded(draft)) as? [String: Any])
        XCTAssertEqual(output["targetUuid"] as? String, "abcdef12-3456-7890-abcd-ef1234567890")
        XCTAssertEqual(output["confirmedTargetUuid"] as? String, output["targetUuid"] as? String)
    }

    func testUnknownKeysAreNotDroppedButBackendRejectsSave() throws {
        let (_, store) = try fixture()
        let doc = try store.load()
        var draft = doc.initial
        draft.gap = "55"
        XCTAssertThrowsError(try doc.encoded(draft))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.backup.path))
    }

    func testAtomicApplyAndBackupAndExternalEdits() throws {
        let (_, store) = try fixture()
        try Data(#"{"targetUuid":"11111111-1111-4111-8111-111111111111"}"#.utf8).write(to: store.config)
        let doc = try store.load()
        var draft = doc.initial
        draft.gap = "55"
        var restarted = 0
        try store.apply(document: doc, draft: draft, validateBackend: { url in
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            return true
        }, restart: { restarted += 1 })
        XCTAssertEqual(restarted, 1)
        XCTAssertEqual(try Data(contentsOf: store.backup), doc.original)
        let new = try store.load()
        XCTAssertEqual(new.initial.gap, "55")
        let permissions = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: store.config.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(permissions.intValue & 0o777, 0o600)
        XCTAssertThrowsError(try store.apply(document: doc, draft: draft, validateBackend: { _ in true }, restart: {}))
    }

    func testApplyTightensGroupAndWorldReadableConfig() throws {
        let (_, store) = try fixture()
        try Data(#"{"targetUuid":"11111111-1111-4111-8111-111111111111"}"#.utf8).write(to: store.config)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: store.config.path)
        let doc = try store.load()
        var draft = doc.initial
        draft.gap = "61"
        try store.apply(document: doc, draft: draft, validateBackend: { _ in true }, restart: {})
        var mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: store.config.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.intValue & 0o777, 0o600)
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: store.config.path)
        let again = try store.load()
        var second = again.initial
        second.gap = "62"
        var attempts = 0
        XCTAssertThrowsError(try store.apply(document: again, draft: second, validateBackend: { _ in true },
                        restart: { attempts += 1; if attempts == 1 { throw ControlError.failed("restart") } }))
        mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: store.config.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.intValue & 0o777, 0o600)
    }

    func testScriptSafetyWarnsOnlyForChangeableOrMissingScripts() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("snap-script-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let script = dir.appendingPathComponent("action.sh")
        try Data("#!/bin/sh\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        XCTAssertNil(ScriptSafety.warning(for: script.path))
        XCTAssertNil(ScriptSafety.warning(for: ""))
        try FileManager.default.setAttributes([.posixPermissions: 0o722], ofItemAtPath: script.path)
        let warning = try XCTUnwrap(ScriptSafety.warning(for: script.path))
        XCTAssertFalse(warning.contains(script.path))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: dir.path)
        XCTAssertNotNil(ScriptSafety.warning(for: script.path))
        XCTAssertNotNil(ScriptSafety.warning(for: dir.appendingPathComponent("missing.sh").path))
        XCTAssertNotNil(ScriptSafety.warning(for: script.path, uid: getuid() &+ 1234))
    }

    func testBackendRejectionAndRestartFailureRollback() throws {
        let (_, store) = try fixture()
        try Data(#"{"targetUuid":"11111111-1111-4111-8111-111111111111"}"#.utf8).write(to: store.config)
        let doc = try store.load()
        var draft = doc.initial
        draft.gap = "55"
        XCTAssertThrowsError(try store.apply(document: doc, draft: draft, validateBackend: { _ in false }, restart: {}))
        XCTAssertEqual(try Data(contentsOf: store.config), doc.original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.backup.path))
        XCTAssertThrowsError(try store.apply(document: doc, draft: draft, validateBackend: { _ in
            throw ValidationRunnerError.timeout
        }, restart: { XCTFail("Must not restart") })) { error in
            guard case ValidationRunnerError.timeout = error else { return XCTFail("Original error was discarded") }
        }
        var restarts = 0
        XCTAssertThrowsError(try store.apply(document: doc, draft: draft, validateBackend: { _ in true }, restart: {
            restarts += 1
            if restarts == 1 { throw ControlError.failed("fail") }
        }))
        XCTAssertEqual(restarts, 2)
        XCTAssertEqual(try Data(contentsOf: store.config), doc.original)
        XCTAssertEqual(try Data(contentsOf: store.backup), doc.original)
    }

    func testRollbackDoesNotOverwriteExternalChange() throws {
        let (_, store) = try fixture()
        try Data(#"{"targetUuid":"11111111-1111-4111-8111-111111111111"}"#.utf8).write(to: store.config)
        let doc = try store.load()
        var draft = doc.initial
        draft.gap = "55"
        let external = Data("external".utf8)
        var restarts = 0
        XCTAssertThrowsError(try store.apply(document: doc, draft: draft, validateBackend: { _ in true }, restart: {
            restarts += 1
            try external.write(to: store.config)
            throw ControlError.failed("fail")
        }))
        XCTAssertEqual(restarts, 1)
        XCTAssertEqual(try Data(contentsOf: store.config), external)
        XCTAssertEqual(try Data(contentsOf: store.backup), doc.original)
    }

    func testExternalEditDuringValidationIsNotOverwritten() throws {
        let (_, store) = try fixture()
        try Data(#"{"targetUuid":"11111111-1111-4111-8111-111111111111"}"#.utf8).write(to: store.config)
        let doc = try store.load()
        var draft = doc.initial
        draft.gap = "55"
        let external = Data("external-change".utf8)
        XCTAssertThrowsError(try store.apply(document: doc, draft: draft, validateBackend: { _ in
            try external.write(to: store.config)
            return true
        }, restart: { XCTFail("Must not restart") }))
        XCTAssertEqual(try Data(contentsOf: store.config), external)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.backup.path))
    }

    func testRollbackRestartFailureIsReported() throws {
        let (_, store) = try fixture()
        try Data(#"{"targetUuid":"11111111-1111-4111-8111-111111111111"}"#.utf8).write(to: store.config)
        let doc = try store.load()
        var draft = doc.initial
        draft.gap = "55"
        var calls = 0
        do {
            try store.apply(document: doc, draft: draft, validateBackend: { _ in true }, restart: {
                calls += 1
                throw ControlError.failed("offline")
            })
            XCTFail("Must report the failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("restored"))
        }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(try Data(contentsOf: store.config), doc.original)
    }
}

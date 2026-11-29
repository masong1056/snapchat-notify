import XCTest
@testable import SnapCore

final class SettingsTests: XCTestCase {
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
        XCTAssertTrue(document.initial.shortcutInputFields.isEmpty)
        var draft = document.initial
        draft.shortcutInputFields = ["sender", "activity"]
        XCTAssertEqual(try document.reviewChanges(draft).map(\.field), ["Shortcut input"])
        let output = try XCTUnwrap(JSONSerialization.jsonObject(with: document.encoded(draft)) as? [String: Any])
        let trigger = try XCTUnwrap(output["trigger"] as? [String: Any])
        XCTAssertEqual(trigger["shortcutInputFields"] as? [String], ["sender", "activity"])
        XCTAssertEqual(try ConfigDocument(data: document.encoded(draft)).initial.shortcutInputFields, draft.shortcutInputFields)
        draft.shortcutInputFields = ["body"]
        XCTAssertThrowsError(try document.reviewChanges(draft))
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

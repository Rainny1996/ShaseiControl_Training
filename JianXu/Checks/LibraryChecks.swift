import Foundation

@main struct LibraryChecks {
    enum CheckFailure: Error { case expectation(String) }

    static func check(_ condition: Bool, _ message: String) throws {
        if !condition { throw CheckFailure.expectation(message) }
    }

    static func rejects(_ message: String, action: () async throws -> Void) async throws {
        do { try await action() }
        catch { return }
        throw CheckFailure.expectation(message)
    }

    static func main() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("JianXu-library-check-" + UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LocalLibrary(directory: dir)
        let password = "test-password-1"
        let newPassword = "test-password-2"
        let code = UUID().uuidString
        let replacement = UUID().uuidString
        let initial = try await store.create(password: password, recovery: code)
        try await rejects("existing library overwritten") {
            _ = try await store.create(password: newPassword, recovery: replacement)
        }
        try await rejects("incorrect password accepted") {
            _ = try await store.unlock(password: "invalid-test")
        }
        var demo = LibrarySnapshot.demonstration
        demo.configurationName = "isolated-demonstration"
        var snapshot = initial.snapshot
        snapshot.configurationName = "test-configuration-marker"
        let changed = try await store.save(snapshot, from: initial)
        try await rejects("stale session overwrote a later snapshot") {
            _ = try await store.save(demo, from: initial)
        }
        let restarted = LocalLibrary(directory: dir)
        let beforeRecovery = try await restarted.unlock(password: password)
        try check(beforeRecovery.snapshot == changed.snapshot, "reopen changed real snapshot")
        try check(beforeRecovery.snapshot.entries.isEmpty, "demonstration rows entered real library")
        let file = dir.appendingPathComponent("library.vault")
        let disk = try Data(contentsOf: file)
        try check(!String(decoding: disk, as: UTF8.self).contains(snapshot.configurationName),
                  "configuration marker appeared on disk in plaintext")
        try await rejects("incorrect recovery code accepted") {
            _ = try await restarted.recover(code: UUID().uuidString, newPassword: newPassword,
                                            replacement: replacement)
        }
        try check(try Data(contentsOf: file) == disk, "wrong recovery code wrote to disk")
        let recovered = try await restarted.recover(code: code, newPassword: newPassword,
                                                    replacement: replacement)
        try check(recovered.snapshot == snapshot, "recovery changed snapshot")
        try await rejects("old password remained valid") {
            _ = try await restarted.unlock(password: password)
        }
        try await rejects("old recovery code remained valid") {
            _ = try await restarted.recover(code: code, newPassword: password, replacement: UUID().uuidString)
        }
        let reopened = try await restarted.unlock(password: newPassword)
        try check(reopened.snapshot == snapshot, "new password failed to restore saved state")
        print("PASS: onboarding, wrong credentials, reopen, snapshot consistency, demo isolation, recovery rotation")
    }
}

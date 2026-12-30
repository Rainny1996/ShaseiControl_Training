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
        let legacy = try JSONDecoder().decode(LibrarySnapshot.self,
            from: Data(#"{"configurationName":"legacy","entries":[]}"#.utf8))
        try check(legacy.trainingPreferences == nil, "older library needs new preferences")
        snapshot.trainingPreferences = TrainingPreferences(alwaysShowTime: true, reminderSeconds: 45,
                                                            voiceID: "test-voice")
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
        try await verifyTraining(store: restarted, key: reopened.key)
        print("PASS: onboarding, wrong credentials, reopen, snapshot consistency, demo isolation, recovery rotation")
    }

    private static func verifyTraining(store: LocalLibrary, key: Data) async throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var item = TrainingTimeline(date: start, configuration: "计时用例")
        item.addElapsed(260)
        item.switchPhase()
        item.addElapsed(70)
        try check(item.phaseSeconds == 70 && item.effectiveSeconds == 330, "adjustment clock mismatch")
        item.switchPhase()
        try check(item.phaseSeconds == 0 && item.effectiveSeconds == 330, "round clock did not reset")
        item.addElapsed(100)
        let stop = start.addingTimeInterval(430)
        item.interrupt(at: stop)
        item.addElapsed(20)
        try check(item.phaseSeconds == 100 && item.effectiveSeconds == 430, "pause changed clocks")
        item.interrupt(at: stop.addingTimeInterval(20))
        try check(!item.canResume(at: stop.addingTimeInterval(1_800)), "30 minute cutoff admitted")
        try check(item.resume(at: stop.addingTimeInterval(120)), "valid resume rejected")
        item.addElapsed(95)
        try check(item.phaseSeconds == 195, "resume reset phase time")
        item.switchPhase()
        item.addElapsed(85)
        let paused = TrainingCheckpoint(timeline: item, savedAt: start.addingTimeInterval(730)).restored()
        try check(paused.displayedPhase == .adjustment && paused.phaseSeconds == 85
                  && paused.effectiveSeconds == 610, "restored wrong adjustment clocks")
        item.switchPhase()
        item.addElapsed(150)
        item.switchPhase()
        item.addElapsed(100)
        item.switchPhase()
        item.addElapsed(180)
        try check(item.effectiveSeconds == 1_040 && item.totalInterruption == 120,
                  "T1 duration mismatch")
        try check(item.recoveryCount == 3 && item.rounds.count == 4,
                  "T1 count mismatch")
        let checkpoint = TrainingCheckpoint(timeline: item, savedAt: start.addingTimeInterval(1_160))
        let stored = try await store.checkpointTraining(checkpoint, key: key)
        guard let pending = stored.snapshot.trainingDraft else {
            throw CheckFailure.expectation("missing saved draft")
        }
        var recovered = pending.restored()
        try check(recovered.id == item.id && recovered.effectiveSeconds == 1_040 && recovered.phase == .interrupted,
                  "draft recovery accrued time or changed identity")
        recovered.finish(at: checkpoint.savedAt, ending: .marked)
        let saved = try await store.completeTraining(recovered, save: true, key: key)
        let retried = try await store.completeTraining(recovered, save: true, key: key)
        try check(saved.snapshot == retried.snapshot && retried.snapshot.trainingDraft == nil
                  && retried.snapshot.entries.filter { $0.id == item.id }.count == 1,
                  "retry duplicated a record or left draft")
    }
}

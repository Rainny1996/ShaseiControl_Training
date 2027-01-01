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
        try verifyReminders()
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
        try await verifyReminderDraft(store: restarted, key: reopened.key, password: newPassword)
        try await verifyJournal(store: restarted, key: reopened.key, password: newPassword)
        try await verifyBackup(store: restarted, password: newPassword)
        try verifyAnalytics()
        print("PASS: onboarding, wrong credentials, reopen, snapshot consistency, demo isolation, recovery rotation")
    }

    private static func verifyReminders() throws {
        let old = try JSONDecoder().decode(TrainingPreferences.self,
            from: Data(#"{"alwaysShowTime":false,"reminderSeconds":60,"voiceID":""}"#.utf8))
        try check(old.adaptive != true && old.confirmationsOnly != true, "legacy options changed")
        let demo = LibrarySnapshot.demonstration
        let history = demo.entries.compactMap(\.training)
        let now = Date()
        let prefs = TrainingPreferences(adaptive: true)
        func makePlan(_ rows: [TrainingTimeline], _ condition: PracticeCondition = .plain,
                      _ options: TrainingPreferences = TrainingPreferences(adaptive: true)) -> ReminderPlan {
            ReminderPlan(history: rows, before: now, condition: condition, preferences: options)
        }
        let plan = makePlan(history)
        try check(history.count == 5 && plan.references.map(\.count) == [5, 5], "demo fixture mismatch")
        try check(plan.references.map(\.scheduled) == [20, 60], "demo schedule mismatch")
        try check(makePlan(history, .lubricant).references[0].count == 0, "mixed groups")
        try check(makePlan(history, .other).references.isEmpty && makePlan(history, .unknown).references.isEmpty,
                  "ineligible condition included")
        try check(makePlan(history, .plain, old).references.isEmpty, "legacy activation")
        var disabled = prefs
        disabled.reminderSeconds = 0
        try check(makePlan(history, .plain, disabled).references.isEmpty, "disabled cue")
        disabled = prefs
        disabled.confirmationsOnly = true
        try check(makePlan(history, .plain, disabled).references.isEmpty, "confirmation only cue")
        let cases = [(24, 0), (25, 15), (30, 20), (60, 50), (90, 76), (120, 102),
                     (180, 153), (300, 270)]
        for (seconds, expected) in cases {
            let ref = RoundReference(samples: Array(repeating: Double(seconds), count: 3), interval: 60)
            try check((ref.target ?? 0) == expected, "incorrect target \(seconds)")
            if seconds == 300 { try check(ref.replaced == 300, "tie should replace later slot") }
        }
        let even = RoundReference(samples: [30, 150, 90, 80], interval: 60)
        try check(even.median == 85 && even.scheduled == 72 && even.replaced == 60, "even median")

        func fixture(_ offset: Int, _ condition: PracticeCondition = .plain,
                     edit: (inout TrainingTimeline) -> Void) -> TrainingTimeline {
            let start = now.addingTimeInterval(-Double(offset * 1000))
            var item = TrainingTimeline(date: start, configuration: "test", condition: condition)
            item.addElapsed(120)
            edit(&item)
            item.finish(at: start.addingTimeInterval(500), ending: .marked)
            return item
        }
        var rows = (1...6).map { day in fixture(day) { $0.switchPhase() } }
        rows[0] = fixture(1) { $0.switchPhase(); $0.describeStop(.early) }
        rows[1] = fixture(2, .lubricant) { $0.switchPhase() }
        let three = makePlan(Array(rows.reversed()))
        try check(three.references[0].count == 3 && three.references[0].scheduled == 102, "five positions")
        rows[2] = fixture(3) { _ in }
        let two = makePlan(rows)
        try check(two.references[0].count == 2 && two.references[0].scheduled == nil, "backfilled sixth")
        rows[3] = fixture(4) { $0.markConditionChange(); $0.switchPhase() }
        rows[4] = fixture(5) {
            let stop = $0.started.addingTimeInterval(120)
            $0.interrupt(at: stop)
            $0.resume(at: stop.addingTimeInterval(10))
            $0.switchPhase()
            $0.switchPhase()
            $0.addElapsed(10)
            $0.switchPhase()
        }
        try check(makePlan(rows).references.map(\.count) == [0, 0], "ineligible or interrupted round")
        var exercise = TrainingTimeline(date: now, configuration: "test", condition: .plain, reminderPlan: three)
        exercise.addElapsed(60)
        try check(exercise.dueCue(after: 59.8, fallbackInterval: 60) == .ordinary, "lost normal cue")
        exercise.addElapsed(42)
        try check(exercise.dueCue(after: 101.9, fallbackInterval: 60) == .focus, "lost focus cue")
        var muted = exercise
        muted.consumeFocus(available: false)
        try check(muted.rounds[0].focus == .skipped, "mute")
        var late = exercise
        late.addElapsed(1)
        late.consumeFocus(available: true)
        try check(late.rounds[0].focus == .skipped, "expired focus")
        var busy = exercise
        busy.consumeFocus(available: true)
        busy.resolveFocus(started: false)
        try check(busy.rounds[0].focus == .skipped, "busy focus")
        exercise.consumeFocus(available: true)
        exercise.resolveFocus(started: true)
        var undone = exercise
        exercise.switchPhase()
        undone.preserveFocusOnUndo(from: exercise)
        try check(undone.dueCue(after: 101, fallbackInterval: 60) == nil, "undo replay")
        undone.addElapsed(18)
        try check(undone.dueCue(after: 119.8, fallbackInterval: 60) == nil, "duplicate at displaced slot")
        undone.addElapsed(60)
        try check(undone.dueCue(after: 179.8, fallbackInterval: 60) == .ordinary, "lost later cue")
        print("PASS: history window, conditions, median, scheduling, disabled, late, busy, undo")
    }

    private static func verifyReminderDraft(store: LocalLibrary, key: Data, password: String) async throws {
        let start = Date()
        let plan = ReminderPlan(history: LibrarySnapshot.demonstration.entries.compactMap(\.training),
                                before: start, condition: .plain, preferences: TrainingPreferences(adaptive: true))
        var item = TrainingTimeline(date: start, configuration: "test", condition: .plain, reminderPlan: plan)
        let stop = start.addingTimeInterval(20)
        var cancelled = item
        cancelled.interrupt(at: start)
        cancelled.resume(at: stop)
        cancelled.addElapsed(20)
        try check(cancelled.dueCue(after: 19, fallbackInterval: 60) == nil, "replay after interruption")
        item.addElapsed(20)
        item.consumeFocus(available: true)
        item.resolveFocus(started: true)
        let checkpoint = TrainingCheckpoint(timeline: item, savedAt: stop)
        _ = try await store.checkpointTraining(checkpoint, key: key)
        let unlocked = try await store.unlock(password: password)
        guard let decoded = unlocked.snapshot.trainingDraft else {
            throw CheckFailure.expectation("missing reminder draft")
        }
        var reopened = decoded.restored()
        reopened.resume(at: stop.addingTimeInterval(2))
        try check(reopened.reminderPlan == plan && reopened.rounds[0].focusStartedAt == 20 &&
                  reopened.dueCue(after: 19.8, fallbackInterval: 30) == nil, "restart replay or plan change")
        let cleared = try await store.completeTraining(reopened, save: false, key: key)
        try check(cleared.snapshot.entries.count == 1, "demo entries leaked")
    }

    private static func verifyAnalytics() throws {
        let lengths: [Double] = [120, 150, 180, 210, 240, 250, 210, 135, 320, 180]
        let entries = lengths.enumerated().map { index, length in
            let date = Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 86_400)
            var training = TrainingTimeline(date: date, configuration: "Test", condition: .plain)
            training.addElapsed(length)
            let end = date.addingTimeInterval(length)
            if index == 8 { training.interrupt(at: end); training.resume(at: end) }
            if index != 7 { training.switchPhase() }
            if index == 9 { training.describeStop(.early) }
            training.finish(at: end, ending: index == 7 ? .marked : .ordinary)
            return LibrarySnapshot.Entry(training: training)
        }
        let windows = TrainingAnalytics(entries: entries).windows()
        let recent = TrainingAnalytics.values(windows.recent, round: 0)
        let previous = TrainingAnalytics.values(windows.previous, round: 0)
        try check(windows.recent.count == 5 && recent.count == 3 && previous.count == 5 &&
                  TrainingAnalytics.median(recent) == 210 && TrainingAnalytics.median(previous) == 180,
                  "analytics filled an excluded position or miscomputed a median")
        let percentage = TrainingAnalytics.percentageChange(from: 180, to: 210)
        try check(percentage.map { abs($0 - (100.0 / 6.0)) < 0.0000001 } == true,
                  "analytics miscomputed a relative percentage")
        try check(TrainingAnalytics.percentageChange(from: 0, to: 210) == nil &&
                  TrainingAnalytics.percentageChange(from: .infinity, to: 210) == nil,
                  "analytics exposed a percentage for an invalid zero or non-finite baseline")
        var reportCalendar = Calendar(identifier: .gregorian)
        reportCalendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let reportDate = reportCalendar.date(from: DateComponents(year: 2024, month: 1, day: 3, hour: 12))!
        var privateRow = PrivateActivity(kind: .solo, live: false, at: reportDate)
        privateRow.appendEvent(at: JournalMoment(reportDate))
        let reportEntries = entries + [LibrarySnapshot.Entry(activity: privateRow)]
        let report = TrainingAnalytics.report(entries: reportEntries, period: .week, now: reportDate,
                                              calendar: reportCalendar)
        let reportTimeline = TrainingAnalytics.timeline(entries: reportEntries, period: .week, now: reportDate,
                                                        calendar: reportCalendar)
        try check(report.privateActivityCount == 1, "period report missed private activity")
        try check(report.privateByKind[.solo] == 1, "period report lost private kind")
        try check(report.privateEvents >= 1 && report.eventCount >= report.privateEvents,
                  "period report lost private event")
        try check(reportTimeline.contains { $0.activity?.id == privateRow.id },
                  "period timeline omitted private activity")
        let history = entries.compactMap(\.training)
        if let newest = history.last {
            try check(TrainingAnalytics.previousMatch(for: newest, in: history)?.id == history[6].id,
                      "previous comparison used an interrupted session or different ending")
        }
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        var paired = TrainingTimeline(date: start, configuration: "Test", condition: .plain)
        paired.addElapsed(20)
        paired.switchPhase()
        paired.addElapsed(10)
        paired.switchPhase()
        paired.addElapsed(30)
        paired.finish(at: start.addingTimeInterval(60), ending: .ordinary)
        let pairs = TrainingAnalytics(entries: [.init(training: paired)]).adjustmentPairs
        try check(pairs.count == 1 && pairs.first?.adjustment == 10 && pairs.first?.practice == 30,
                  "adjacent stages did not produce one pair")
    }

    private static func verifyBackup(store: LocalLibrary, password: String) async throws {
        let original = try await store.unlock(password: password)
        let draft = TrainingTimeline(date: Date(), configuration: "Backup exclusion")
        let running = try await store.checkpointTraining(.init(timeline: draft, savedAt: Date()), key: original.key)
        let backupPassword = "backup-fixture-2026"
        let file = try await store.makeBackup(session: running, applicationPassword: password, backupPassword: backupPassword)
        try await rejects("wrong backup password accepted") {
            _ = try await store.inspectBackup(file, password: "wrong-backup-password")
        }
        let backup = try await store.inspectBackup(file, password: backupPassword)
        try check(backup.library.trainingDraft == nil && backup.library.entries == original.snapshot.entries,
                  "backup omitted saved records or included a draft")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let clean = LocalLibrary(directory: directory)
        let cleanPassword = "clean-fixture-2026"
        let initial = try await clean.create(password: cleanPassword, recovery: "clean-recovery-fixture")
        let preview = await clean.previewRestore(backup, into: initial.snapshot)
        let ids = Set(preview.selected.map(\.id))
        try check(!ids.isEmpty && ids.count == original.snapshot.entries.count, "clean preview missed records")
        let restored = try await clean.restore(backup, selected: ids, session: initial,
                                               applicationPassword: cleanPassword, includeSettings: true)
        let reopened = try await clean.unlock(password: cleanPassword)
        let repeated = await clean.previewRestore(backup, into: reopened.snapshot)
        try check(reopened.snapshot == backup.library && reopened.snapshot == restored.snapshot && repeated.selected.isEmpty &&
                  repeated.identical == ids.count, "restore duplicated records or did not persist")
        let folder = directory.appendingPathComponent("copies", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let manual = folder.appendingPathComponent("manual.bin")
        try file.write(to: manual)
        let dates = (0...3).map { Date(timeIntervalSince1970: 1_700_000_000 + Double($0) * 86_400) }
        for date in dates + [dates[3]] {
            try await clean.writeAutomaticBackup(session: reopened, applicationPassword: cleanPassword,
                                                  backupPassword: backupPassword, folder: folder, date: date)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        let manualCopy = try Data(contentsOf: manual)
        try check(names.count == 4 && manualCopy == file, "rotation touched manual files or kept extra dates")
        if let owner = reopened.snapshot.entries.first(where: { $0.standalone == nil && !$0.events.isEmpty }) {
            let kept = try await clean.applyJournal(.remove(owner.id, keepEvents: true), key: reopened.key)
            let preview = await clean.previewRestore(backup, into: kept.snapshot)
            try check(preview.reconnected[owner.id] == Set(owner.events.map(\.id)), "retained events were not linked in preview")
            let merged = try await clean.restore(backup, selected: [owner.id], session: kept,
                                                  applicationPassword: cleanPassword)
            try check(merged.snapshot.entries.filter { $0.id == owner.id }.count == 1 &&
                      merged.snapshot.timeline.count == reopened.snapshot.timeline.count,
                      "restore duplicated a retained event")
        } else {
            throw CheckFailure.expectation("missing linked event fixture")
        }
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

import Foundation

extension LibraryChecks {
    static func verifyJournal(store: LocalLibrary, key: Data, password: String) async throws {
        let day = Date(timeIntervalSince1970: 1_700_000_000)
        var model = LibrarySnapshot()
        let dateOnly = PrivateActivity(kind: .solo, live: false, at: day)
        let other = PrivateActivity(kind: .partner, live: false, at: day)
        try model.storeEntry(.init(activity: dateOnly))
        try model.storeEntry(.init(activity: other))
        try check(model.timeline.count == 2 && model.entries.count == 2 &&
                  model.timeline.allSatisfy { $0.moment.instant == nil }, "date-only sessions merged or given an instant")
        try check(model.interval(before: day.addingTimeInterval(86400)).contains("不确定"), "false exact interval")

        var live = PrivateActivity(kind: .solo, live: true, at: day)
        live.leave(at: day.addingTimeInterval(60))
        live.returnAt(day.addingTimeInterval(660))
        live.splits = [day.addingTimeInterval(670)]
        let end = day.addingTimeInterval(720)
        try check(live.elapsed(at: end) == 720, "lock screen deducted")
        var leftEarly = live
        leftEarly.splits = []
        leftEarly.finish(at: day.addingTimeInterval(300))
        try check(leftEarly.away.first?.end == leftEarly.end && leftEarly.validation == nil,
                  "corrected end left an invalid away segment")
        live.togglePause(at: day.addingTimeInterval(675))
        live.togglePause(at: day.addingTimeInterval(705))
        live.appendEvent(at: JournalMoment(end), marked: true)
        live.appendEvent(at: JournalMoment(end), marked: true)
        try check(live.running && live.events[0].id != live.events[1].id, "mark ended or merged events")
        _ = try await store.applyJournal(.checkpoint(live), key: key)
        let reopened = try await store.unlock(password: password)
        try check(reopened.snapshot.privateDraft == live, "draft failed to reopen")
        let conflicting = TrainingTimeline(date: day, configuration: "conflict")
        try await rejects("two drafts allowed") {
            _ = try await store.checkpointTraining(TrainingCheckpoint(timeline: conflicting, savedAt: day), key: key)
        }
        live.finish(at: end)
        try check(live.elapsed(at: end) == 690, "manual pause mismatch")
        let row = LibrarySnapshot.Entry(activity: live)
        let first = try await store.applyJournal(.save(row, editing: false), key: key)
        let second = try await store.applyJournal(.save(row, editing: false), key: key)
        try check(first.snapshot == second.snapshot && second.snapshot.privateDraft == nil,
                  "private retry changed state")
        let kept = try await store.applyJournal(.remove(row.id, keepEvents: true), key: key)
        let detached = kept.snapshot.entries.compactMap(\.standalone)
        try check(Set(detached.map(\.id)) == Set(live.events.map(\.id)) &&
                  detached.allSatisfy { $0.round == nil && $0.markedAt == nil }, "retained event identity or privacy")

        let tool = JournalItem(name: "private-marker")
        var tag = JournalItem(name: "tag1", tag: true)
        var corrected = dateOnly
        corrected.background.items = [tool.id]
        corrected.background.tagIDs = [tag.id]
        try model.apply(.item(tool))
        try model.apply(.item(tag))
        try model.storeEntry(.init(activity: corrected), editing: true)
        let stale = LibrarySnapshot.Entry(activity: corrected)
        do {
            try model.storeEntry(stale, editing: true)
            throw CheckFailure.expectation("stale edit overwrote a newer revision")
        } catch LocalLibrary.Failure.staleSession {}
        guard var latest = model.entries.first(where: { $0.id == corrected.id }) else {
            throw CheckFailure.expectation("missing first revision")
        }
        corrected.background.note = "second edit"
        latest.activity = corrected
        try model.storeEntry(latest, editing: true)
        try model.apply(.erase(tool.id))
        tag.name = "renamed"
        tag.archived = true
        try model.apply(.item(tag))
        let tagText = model.entries.first { $0.id == corrected.id }?.background.tagNames(in: model.items ?? [])
        try check(tagText == "renamed", "tag rename or archive detached a record")
        try model.apply(.erase(tag.id))
        let changed = model.entries.first { $0.id == corrected.id }
        try check(changed?.background.tagIDs == [] && changed?.revisions?.allSatisfy {
            $0.background.tagIDs?.isEmpty != false
        } == true, "tag remained in revisions")
        try check(changed?.revisions?.count == 2 && changed?.background.items.isEmpty == true &&
                  changed?.revisions?.allSatisfy { $0.background.items.isEmpty } == true, "item history leak")
        try model.removeEntry(corrected.id, keepEvents: false)
        try check(model.timeline.count == 1 && model.entries.count == 1, "linked deletion")

        var log = LibrarySnapshot()
        let reference = day.addingTimeInterval(5 * 86400)
        var activity = PrivateActivity(kind: .solo, live: false, at: day)
        activity.changeStart(to: JournalMoment(day))
        try log.storeEntry(.init(activity: activity))
        try check(log.interval(before: reference).contains("5 天"), "initial interval")
        activity.changeStart(to: JournalMoment(day.addingTimeInterval(4 * 86400)))
        try log.storeEntry(.init(activity: activity), editing: true)
        try check(log.interval(before: reference).contains("1 天"), "interval correction")
        var training = TrainingTimeline(date: day, configuration: "end")
        training.addElapsed(30)
        training.switchPhase()
        training.addElapsed(15)
        training.finish(at: day.addingTimeInterval(45), ending: .marked)
        let identity = training.resolvedReview.event?.id
        var interrupted = TrainingTimeline(date: day, configuration: "估计")
        interrupted.addElapsed(10)
        interrupted.interrupt(at: day.addingTimeInterval(10))
        interrupted.resume(at: day.addingTimeInterval(40))
        interrupted.finish(at: day.addingTimeInterval(40), ending: .ordinary)
        try check(interrupted.setEstimatedPractice(20, interruption: 0) && interrupted.reviewSeconds == 30 &&
                  interrupted.effectiveSeconds == 10 && interrupted.rounds[0].interrupted, "estimated time changed measured sample")
        try check(!interrupted.setEstimatedPractice(31, interruption: 0) && interrupted.estimatedPractice == 20, "invalid estimate saved")
        try check(interrupted.setEstimatedPractice(0, interruption: 0) && interrupted.reviewSeconds == 10, "clear estimate")
        var shifted = training
        try shifted.moveBoundary(round: 0, adjustment: false, seconds: 25)
        try check(shifted.rounds[0].adjustment == 20 && shifted.effectiveSeconds == 45 &&
                  shifted.endedAt == training.endedAt && shifted.resolvedReview.event?.id == identity,
                  "boundary changed end, total or event")
        var legacy = training
        legacy.review = nil
        let oldData = try JSONEncoder().encode(legacy)
        let readAgain = try JSONDecoder().decode(TrainingTimeline.self, from: oldData)
        try check(readAgain.resolvedReview.event?.id == legacy.resolvedReview.event?.id &&
                  readAgain.resolvedReview.event?.id != legacy.id, "unstable legacy mark")
        legacy.updateEventPrecision(.stage)
        legacy.moveStart(to: reference)
        let moved = legacy.resolvedReview.event
        try check(moved?.moment.instant == nil && moved?.moment == JournalMoment(reference.addingTimeInterval(45), .stage)
                  && moved?.markedAt == reference.addingTimeInterval(45), "stage precision lost after date change")
        try training.correctBoundary(round: 0, adjustment: true, seconds: 8, estimated: true)
        try check(training.effectiveSeconds == 38 && training.recoveryCount == 0 &&
                  training.endedAt == day.addingTimeInterval(38) && training.resolvedReview.event?.id == identity &&
                  training.resolvedReview.event?.moment.precision == .estimate, "late mark")
        training.updateReview(TrainingReview(answer: .none))
        try check(training.resolvedReview.event == nil && training.resolvedReview.answer == .none, "negative outcome")
        print("PASS: private timing, dates, multi-event retry, draft exclusivity, retention, revisions, intervals, late marks")
    }
}

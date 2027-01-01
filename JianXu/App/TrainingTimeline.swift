import Foundation

struct TrainingPreferences: Codable, Equatable, Sendable {
    var alwaysShowTime = false
    var reminderSeconds = 60
    var voiceID = ""
    var adaptive: Bool?
    var confirmationsOnly: Bool?
    var weeklyPlan: WeeklyPlan? = nil
}

struct TrainingTimeline: Codable, Equatable, Sendable, Identifiable {
    enum Phase: String, Codable, Sendable { case practice, adjustment, interrupted, finished }
    enum Feeling: String, Codable, CaseIterable, Hashable, Sendable {
        case comfortable = "仍有余地"
        case effortful = "比较吃力"
        case early = "提前暂停"
        case uncertain = "说不清楚"
    }

    enum Ending: String, Codable, Sendable {
        case ordinary = "普通结束 · 是否发生未填写"
        case marked = "已标记事件"
    }

    struct Round: Codable, Equatable, Sendable {
        var practice: TimeInterval = 0
        var adjustment: TimeInterval?
        var feeling: Feeling?
        var interrupted = false
        var focus: FocusOutcome?
        var focusStartedAt: TimeInterval?
    }

    let id: UUID
    private(set) var started: Date
    let timeZone: String
    var configuration: String
    var health: HealthContext?
    var customConfigurationLabel: Bool?
    let condition: PracticeCondition?
    let reminderPlan: ReminderPlan?
    private(set) var changedFromRound: Int?
    private(set) var rounds = [Round()]
    private(set) var phase: Phase = .practice
    private(set) var interruptedAt: Date?
    private(set) var priorPhase: Phase?
    private(set) var totalInterruption: TimeInterval = 0
    private(set) var ending: Ending?
    private(set) var endedAt: Date?
    var review: TrainingReview?
    private(set) var originalFinish: Date?
    private(set) var interruptionLog: [DateInterval]?
    private(set) var estimatedPracticeByInterruption: [Int: Int]?

    var estimatedPractice: Int { estimatedPracticeByInterruption?.values.reduce(0, +) ?? 0 }
    var reviewSeconds: Double { effectiveSeconds + Double(estimatedPractice) }

    mutating func setEstimatedPractice(_ seconds: Int, interruption index: Int) -> Bool {
        guard phase == .finished, let spans = interruptionLog, spans.indices.contains(index),
              seconds >= 0, Double(seconds) <= spans[index].duration else { return false }
        var estimates = estimatedPracticeByInterruption ?? [:]
        estimates[index] = seconds == 0 ? nil : seconds
        estimatedPracticeByInterruption = estimates.isEmpty ? nil : estimates
        return true
    }

    init(id: UUID = UUID(), date: Date, timeZone: String = TimeZone.current.identifier,
         configuration: String, condition: PracticeCondition = .unknown, reminderPlan: ReminderPlan? = nil) {
        self.id = id
        started = date
        self.timeZone = timeZone
        self.configuration = configuration
        self.condition = condition
        self.reminderPlan = reminderPlan
        prepareFocus()
    }

    private mutating func prepareFocus() {
        guard currentReference?.scheduled != nil else { return }
        rounds[rounds.count - 1].focus = changedFromRound == nil ? .pending : .cancelled
    }

    mutating func markConditionChange() {
        guard changedFromRound == nil, phase != .finished else { return }
        changedFromRound = rounds.count - 1
        cancelFocus()
    }

    private mutating func cancelFocus() {
        guard let index = rounds.indices.last else { return }
        if rounds[index].focus == .pending { rounds[index].focus = .cancelled }
        if rounds[index].focus == .requested { rounds[index].focus = .skipped }
    }

    mutating func consumeFocus(available: Bool) {
        guard phase == .practice, let due = currentReference?.scheduled,
              rounds.last?.focus == .pending, phaseSeconds >= Double(due) else { return }
        let timely = phaseSeconds - Double(due) < 1
        rounds[rounds.count - 1].focus = available && timely ? .requested : .skipped
    }

    mutating func resolveFocus(started: Bool) {
        guard phase == .practice, rounds.last?.focus == .requested else { return }
        let index = rounds.count - 1
        rounds[index].focus = started ? .started : .skipped
        if started { rounds[index].focusStartedAt = rounds[index].practice }
    }

    mutating func preserveFocusOnUndo(from newer: TrainingTimeline) {
        guard id == newer.id, rounds.count == newer.rounds.count,
              let last = newer.rounds.last, last.focus != nil else { return }
        let index = rounds.count - 1
        rounds[index].focus = last.focus
        rounds[index].focusStartedAt = last.focusStartedAt
    }

    var effectiveSeconds: TimeInterval {
        rounds.reduce(0) { $0 + $1.practice + ($1.adjustment ?? 0) }
    }
    var recoveryCount: Int { rounds.count - 1 }

    var displayedPhase: Phase { priorPhase ?? phase }

    var phaseSeconds: TimeInterval {
        guard let round = rounds.last else { return 0 }
        return displayedPhase == .adjustment ? (round.adjustment ?? 0) : round.practice
    }

    mutating func addElapsed(_ seconds: TimeInterval) {
        guard seconds.isFinite, seconds > 0, let index = rounds.indices.last else { return }
        if phase == .practice { rounds[index].practice += seconds }
        if phase == .adjustment { rounds[index].adjustment = (rounds[index].adjustment ?? 0) + seconds }
    }

    mutating func switchPhase() {
        guard let index = rounds.indices.last else { return }
        switch phase {
        case .practice:
            cancelFocus()
            rounds[index].adjustment = 0
            phase = .adjustment
        case .adjustment:
            rounds.append(Round(interrupted: rounds[index].interrupted))
            phase = .practice
            prepareFocus()
        case .interrupted, .finished:
            break
        }
    }

    mutating func describeStop(_ feeling: Feeling) {
        guard phase == .adjustment, let index = rounds.indices.last else { return }
        rounds[index].feeling = feeling
    }

    mutating func interrupt(at date: Date) {
        guard phase == .practice || phase == .adjustment,
              let index = rounds.indices.last else { return }
        cancelFocus()
        priorPhase = phase
        interruptedAt = date
        rounds[index].interrupted = true
        phase = .interrupted
    }

    func canResume(at date: Date) -> Bool {
        guard phase == .interrupted, let interruptedAt else { return false }
        let interval = date.timeIntervalSince(interruptedAt)
        return interval >= 0 && interval < 1_800
    }

    @discardableResult mutating func resume(at date: Date, nextRound: Bool = false) -> Bool {
        guard canResume(at: date), let priorPhase, let interruptedAt,
              !nextRound || priorPhase == .adjustment else { return false }
        recordInterruption(from: interruptedAt, until: date)
        phase = priorPhase
        self.priorPhase = nil
        self.interruptedAt = nil
        if nextRound { switchPhase() }
        return true
    }

    mutating func finish(at date: Date, ending: Ending) {
        guard phase != .finished else { return }
        cancelFocus()
        if let interruptedAt { recordInterruption(from: interruptedAt, until: date) }
        phase = .finished
        self.ending = ending
        endedAt = date
        originalFinish = date
        var details = resolvedReview
        if details.event != nil { details.event?.id = UUID() }
        review = details
        interruptedAt = nil
        priorPhase = nil
    }

    private mutating func recordInterruption(from start: Date, until end: Date) {
        let span = DateInterval(start: start, end: max(start, end))
        totalInterruption += span.duration
        interruptionLog = (interruptionLog ?? []) + [span]
    }

    var resolvedReview: TrainingReview {
        if let review { return review }
        guard ending == .marked, let end = endedAt else { return TrainingReview() }
        // Read old marks deterministically, without modifying an unlocked snapshot.
        var bytes = id.uuid
        bytes.15 ^= 1
        let event = PersonalEvent(id: UUID(uuid: bytes), moment: JournalMoment(end), source: "个人训练",
                                  markedAt: end, round: rounds.count, stage: lastStage)
        return TrainingReview(answer: .occurred, event: event)
    }

    var lastStage: String { rounds.last?.adjustment == nil ? "练习" : "调节" }

    var approximateEnd: Bool {
        resolvedReview.event.map { $0.moment.precision != .exact } ?? false
    }

    // Move one boundary, preserving both the end instant and the combined
    // duration of the adjacent stages. Never silently move an interruption.
    mutating func moveBoundary(round index: Int, adjustment: Bool, seconds: Double) throws {
        guard phase == .finished, seconds.isFinite, seconds >= 0, rounds.indices.contains(index),
              !rounds[index].interrupted, let pause = rounds[index].adjustment else {
            throw LocalLibrary.Failure.malformed
        }
        if adjustment {
            guard rounds.indices.contains(index + 1), !rounds[index + 1].interrupted else {
                throw LocalLibrary.Failure.malformed
            }
            let remaining = pause + rounds[index + 1].practice - seconds
            guard remaining > 0 else { throw LocalLibrary.Failure.malformed }
            rounds[index].adjustment = seconds
            rounds[index + 1].practice = remaining
        } else {
            let remaining = rounds[index].practice + pause - seconds
            guard seconds > 0, remaining >= 0 else { throw LocalLibrary.Failure.malformed }
            rounds[index].practice = seconds
            rounds[index].adjustment = remaining
        }
    }

    mutating func updateEventPrecision(_ precision: JournalMoment.Precision) {
        var value = resolvedReview
        guard var event = value.event, let end = endedAt else { return }
        event.moment = JournalMoment(end, precision)
        value.event = event
        updateReview(value)
    }

    mutating func updateReview(_ value: TrainingReview) {
        guard phase == .finished else { return }
        review = value
        ending = value.answer == .occurred ? .marked : .ordinary
    }

    mutating func moveStart(to date: Date) {
        guard let end = endedAt else { return }
        let delta = date.timeIntervalSince(started)
        guard end.addingTimeInterval(delta) <= Date() else { return }
        var value = resolvedReview
        if var event = value.event {
            let time = event.moment.instant ?? end
            event.moment = JournalMoment(time.addingTimeInterval(delta), event.moment.precision)
            event.markedAt = event.markedAt?.addingTimeInterval(delta)
            value.event = event
        }
        started = date
        endedAt = end.addingTimeInterval(delta)
        originalFinish = originalFinish?.addingTimeInterval(delta)
        interruptionLog = interruptionLog?.map { DateInterval(start: $0.start.addingTimeInterval(delta), duration: $0.duration) }
        updateReview(value)
    }

    mutating func recall(_ feeling: Feeling?, index: Int) {
        guard rounds.indices.contains(index), rounds[index].adjustment != nil else { return }
        var details = resolvedReview
        rounds[index].feeling = feeling
        if !details.recalled.contains(index) { details.recalled.append(index) }
        updateReview(details)
    }

    mutating func correctBoundary(round index: Int, adjustment: Bool, seconds: Double,
                                  estimated: Bool) throws {
        guard phase == .finished, rounds.indices.contains(index), seconds.isFinite, seconds >= 0,
              let oldEnd = endedAt, var event = resolvedReview.event else {
            throw LocalLibrary.Failure.malformed
        }
        let chosen = rounds[index]
        guard seconds <= (adjustment ? chosen.adjustment ?? -1 : chosen.practice) else {
            throw LocalLibrary.Failure.malformed
        }
        let oldTotal = effectiveSeconds
        rounds = Array(rounds.prefix(index + 1))
        if adjustment {
            rounds[index].adjustment = seconds
        } else {
            rounds[index].practice = seconds
            rounds[index].adjustment = nil
            rounds[index].feeling = nil
        }
        var end = oldEnd.addingTimeInterval(effectiveSeconds - oldTotal)
        if let log = interruptionLog {
            end = started.addingTimeInterval(effectiveSeconds)
            var retained: [DateInterval] = []
            for pause in log where pause.start < end {
                end.addTimeInterval(pause.duration)
                retained.append(pause)
            }
            interruptionLog = retained
            estimatedPracticeByInterruption = estimatedPracticeByInterruption?.filter { $0.key < retained.count }
            totalInterruption = retained.reduce(0) { $0 + $1.duration }
        }
        originalFinish = originalFinish ?? oldEnd
        endedAt = min(end, oldEnd)
        event.round = index + 1
        event.stage = lastStage
        event.moment = JournalMoment(min(end, oldEnd), estimated ? .estimate : .exact)
        var details = resolvedReview
        details.event = event
        details.recalled.removeAll { $0 > index || ($0 == index && !adjustment) }
        updateReview(details)
    }
}

struct HealthContext: Codable, Equatable, Sendable {
    var captured: Date?
    var values: [String: String] = [:]
    var manual: Set<String> = []
    static let fields = ["24 小时运动（分）", "7 天运动（分）", "上次运动类型", "上次运动（分）", "距运动结束（小时）", "24 小时步数", "24 小时活动能量（千卡）", "最近一夜睡眠（小时）", "7 夜平均睡眠（小时）", "有效夜数", "睡眠质量", "饮酒", "相关药物"]
}

struct TrainingCheckpoint: Codable, Equatable, Sendable {
    var timeline: TrainingTimeline
    var savedAt: Date

    func restored() -> TrainingTimeline {
        var result = timeline
        result.interrupt(at: savedAt)
        return result
    }
}

import Foundation

struct TrainingPreferences: Codable, Equatable, Sendable {
    var alwaysShowTime = false
    var reminderSeconds = 60
    var voiceID = ""
    var adaptive: Bool?
    var confirmationsOnly: Bool?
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
    let started: Date
    let timeZone: String
    let configuration: String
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
        totalInterruption += date.timeIntervalSince(interruptedAt)
        phase = priorPhase
        self.priorPhase = nil
        self.interruptedAt = nil
        if nextRound { switchPhase() }
        return true
    }

    mutating func finish(at date: Date, ending: Ending) {
        guard phase != .finished else { return }
        cancelFocus()
        if let interruptedAt { totalInterruption += max(0, date.timeIntervalSince(interruptedAt)) }
        phase = .finished
        self.ending = ending
        endedAt = date
        interruptedAt = nil
        priorPhase = nil
    }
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

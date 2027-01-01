import Combine
import Foundation

@MainActor final class TrainingController: ObservableObject {
    @Published private(set) var timeline: TrainingTimeline?
    @Published private(set) var showTime = false
    @Published private(set) var undoUntil: TimeInterval?
    private var stageStart: TimeInterval?
    private var lastToggle: TimeInterval?
    private var previous: (TrainingTimeline, TimeInterval?)?
    private var hideTimeAt: TimeInterval?

    var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func reset() {
        timeline = nil
        stageStart = nil
        lastToggle = nil
        clearUndo()
        showTime = false
        hideTimeAt = nil
    }

    func start(configuration: String, condition: PracticeCondition, history: [TrainingTimeline],
               preferences: TrainingPreferences, health: HealthContext? = nil) {
        guard timeline == nil else { return }
        reset()
        let now = Date()
        let plan = ReminderPlan(history: history, before: now, condition: condition, preferences: preferences)
        timeline = TrainingTimeline(date: now, configuration: configuration, condition: condition, reminderPlan: plan)
        timeline?.health = health
        stageStart = uptime
    }

    func markConditionChange() {
        clearUndo()
        mutate { $0.markConditionChange() }
    }

    func consumeFocus(available: Bool) {
        mutate { $0.consumeFocus(available: available) }
    }

    func resolveFocus(sessionID: UUID, round: Int, started: Bool) {
        guard timeline?.id == sessionID, timeline?.rounds.count == round,
              timeline?.rounds.last?.focus == .requested else { return }
        mutate { $0.resolveFocus(started: started) }
    }

    func restore(_ checkpoint: TrainingCheckpoint) {
        reset()
        timeline = checkpoint.restored()
    }

    func visibleTimeline() -> TrainingTimeline? {
        guard var current = timeline else { return nil }
        if let stageStart { current.addElapsed(uptime - stageStart) }
        return current
    }

    func checkpoint() -> TrainingCheckpoint? {
        visibleTimeline().map { TrainingCheckpoint(timeline: $0, savedAt: Date()) }
    }

    @discardableResult func toggle() -> Bool {
        guard let timeline, [.practice, .adjustment].contains(timeline.phase),
              lastToggle.map({ uptime - $0 >= 0.3 }) ?? true else { return false }
        lastToggle = uptime
        rememberUndo()
        mutate { $0.switchPhase() }
        stageStart = uptime
        return true
    }

    func describeStop(_ feeling: TrainingTimeline.Feeling) {
        mutate { $0.describeStop(feeling) }
    }

    func updateFinished(_ value: TrainingTimeline) {
        guard value.phase == .finished, timeline?.id == value.id else { return }
        timeline = value
    }

    @discardableResult func interrupt() -> Bool {
        guard let timeline, [.practice, .adjustment].contains(timeline.phase) else { return false }
        mutate { $0.interrupt(at: Date()) }
        stageStart = nil
        clearUndo()
        return true
    }

    @discardableResult func resume(nextRound: Bool = false) -> Bool {
        guard var current = timeline, current.resume(at: Date(), nextRound: nextRound) else {
            return false
        }
        timeline = current
        stageStart = uptime
        clearUndo()
        return true
    }

    @discardableResult func finish(_ ending: TrainingTimeline.Ending) -> Bool {
        guard let timeline, timeline.phase != .finished else { return false }
        if timeline.phase != .interrupted { rememberUndo() }
        mutate { $0.finish(at: Date(), ending: ending) }
        stageStart = nil
        return true
    }

    @discardableResult func undo() -> Bool {
        guard let previous, let undoUntil, uptime <= undoUntil else { return false }
        var restored = previous.0
        if let timeline { restored.preserveFocusOnUndo(from: timeline) }
        timeline = restored
        stageStart = previous.1
        clearUndo()
        return true
    }

    func revealTime() {
        showTime = true
        hideTimeAt = uptime + 5
    }

    func refresh() {
        if let hideTimeAt, uptime >= hideTimeAt {
            showTime = false
            self.hideTimeAt = nil
        }
        if let undoUntil, uptime > undoUntil { clearUndo() }
    }

    private func mutate(_ action: (inout TrainingTimeline) -> Void) {
        guard var current = visibleTimeline() else { return }
        action(&current)
        timeline = current
        if stageStart != nil { stageStart = uptime }
    }

    private func rememberUndo() {
        guard let timeline else { return }
        previous = (timeline, stageStart)
        undoUntil = uptime + 5
    }

    private func clearUndo() {
        previous = nil
        undoUntil = nil
    }
}

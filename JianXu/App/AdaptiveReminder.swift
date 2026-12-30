import Foundation

enum PracticeCondition: String, Codable, CaseIterable, Sendable {
    case unknown = "跳过填写"
    case plain = "无润滑、无其他辅助刺激"
    case lubricant = "仅使用润滑剂"
    case other = "其他器具或外部刺激"

    var comparable: Bool { self == .plain || self == .lubricant }
}

struct RoundReference: Codable, Equatable, Sendable {
    let count: Int
    let median: Double?
    let target: Int?
    let scheduled: Int?
    let replaced: Int?

    init(samples: [Double], interval: Int) {
        count = samples.count
        let sorted = samples.sorted()
        let middle = count / 2
        let value = count >= 3 ? (sorted[(count - 1) / 2] + sorted[middle]) / 2 : nil
        median = value
        guard let value, value.isFinite, value > 0, value < Double(Int.max / 2),
              interval > 0, interval < Int.max / 2 else {
            target = nil
            scheduled = nil
            replaced = nil
            return
        }
        let seconds = Int(floor(value - min(30, max(10, value * 0.15))))
        guard seconds >= 15 else {
            target = nil
            scheduled = nil
            replaced = nil
            return
        }
        let lower = seconds / interval * interval
        let upper = lower + interval
        let nearest = lower > 0 && seconds - lower < upper - seconds ? lower : upper
        target = seconds
        replaced = nearest
        scheduled = abs(nearest - seconds) <= 10 ? nearest : seconds
    }
}

struct ReminderPlan: Codable, Equatable, Sendable {
    let interval: Int
    let references: [RoundReference]

    init(history: [TrainingTimeline], before start: Date, condition: PracticeCondition,
         preferences: TrainingPreferences) {
        let seconds = preferences.confirmationsOnly == true ? 0 : max(0, preferences.reminderSeconds)
        interval = seconds
        guard preferences.adaptive == true, seconds > 0, condition.comparable else {
            references = []
            return
        }
        // Select the five positions before filtering by condition or round eligibility.
        let recent = history.filter { $0.phase == .finished && $0.started < start }
            .sorted {
                if $0.started == $1.started { return $0.id.uuidString < $1.id.uuidString }
                return $0.started > $1.started
            }.prefix(5)
        var samples = Array(repeating: [Double](), count: recent.map { $0.rounds.count }.max() ?? 0)
        for session in recent where session.condition == condition {
            guard let end = session.endedAt, end >= session.started, end <= start else { continue }
            for (index, round) in session.rounds.enumerated() {
                if round.interrupted || session.changedFromRound.map({ index >= $0 }) == true { break }
                guard let adjustment = round.adjustment, adjustment.isFinite, adjustment >= 0,
                      round.practice.isFinite, round.practice > 0,
                      round.practice <= end.timeIntervalSince(session.started) + 1,
                      round.feeling != .early else { continue }
                samples[index].append(round.practice)
            }
        }
        references = samples.map { RoundReference(samples: $0, interval: seconds) }
    }
}

enum FocusOutcome: String, Codable, Sendable {
    case pending = "待提醒"
    case requested = "尚未确认播放"
    case started = "已开始播放"
    case skipped = "已跳过"
    case cancelled = "已取消"
}

enum PracticeCue: Equatable {
    case ordinary, focus
}

extension TrainingTimeline {
    var currentReference: RoundReference? {
        guard let plan = reminderPlan, plan.references.indices.contains(rounds.count - 1) else { return nil }
        return plan.references[rounds.count - 1]
    }

    // Each poll consumes (previous, now]. Never drain a queue of missed prompts.
    func dueCue(after previous: Double, fallbackInterval: Int) -> PracticeCue? {
        let interval = reminderPlan?.interval ?? fallbackInterval
        guard phase == .practice, interval > 0, phaseSeconds > previous else { return nil }
        let reference = currentReference
        if let due = reference?.scheduled, rounds.last?.focus == .pending,
           phaseSeconds >= Double(due) { return .focus }
        let slot = Int(phaseSeconds) / interval * interval
        guard Double(slot) > previous, phaseSeconds - Double(slot) < 1 else { return nil }
        if slot == reference?.replaced, rounds.last?.focus != .cancelled { return nil }
        return .ordinary
    }
}

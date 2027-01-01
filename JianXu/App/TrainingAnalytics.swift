import Foundation

struct TrainingAnalytics {
    let sessions: [TrainingTimeline]
    let condition: PracticeCondition

    init(entries: [LibrarySnapshot.Entry], condition: PracticeCondition? = nil) {
        sessions = entries.compactMap(\.training).filter { $0.phase == .finished }.sorted {
            if $0.started != $1.started { return $0.started > $1.started }
            return $0.id.uuidString < $1.id.uuidString
        }
        self.condition = condition ?? sessions.first(where: {
            $0.condition?.comparable == true && Self.exclusion($0, round: 0) == nil
        })?.condition ?? .plain
    }

    var baselineSessions: [TrainingTimeline] { sessions.filter { $0.condition == condition } }

    static func exclusion(_ session: TrainingTimeline, round index: Int) -> String? {
        guard session.rounds.indices.contains(index) else { return "未进入该轮" }
        guard session.condition?.comparable == true else { return "训练条件不同或未知" }
        let round = session.rounds[index]
        if round.interrupted { return "中断影响" }
        if let changed = session.changedFromRound, changed <= index { return "条件改变" }
        if round.adjustment == nil { return "未主动停下" }
        if !round.practice.isFinite || round.practice <= 0 { return "时长不可用" }
        return nil
    }

    func windows(size: Int = 5) -> (recent: [TrainingTimeline], previous: [TrainingTimeline]) {
        let sessions = baselineSessions
        return (Array(sessions.prefix(size)), Array(sessions.dropFirst(size).prefix(size)))
    }

    static func median(_ values: [Double]) -> Double? {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return nil }
        return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
    }

    /// Returns the change from the previous value as a percentage.
    /// A zero previous value has no meaningful percentage representation.
    static func percentageChange(from previous: Double, to current: Double) -> Double? {
        guard previous.isFinite, current.isFinite, previous != 0 else { return nil }
        return (current - previous) / abs(previous) * 100
    }

    static func values(_ sessions: [TrainingTimeline], round: Int) -> [Double] {
        sessions.compactMap { exclusion($0, round: round) == nil ? $0.rounds[round].practice : nil }
    }

    struct AdjustmentPair: Identifiable {
        let session: TrainingTimeline
        let round: Int
        let adjustment: Double
        let practice: Double
        let outcome: String
        var id: String { session.id.uuidString + "-" + String(round) }
    }

    var adjustmentPairs: [AdjustmentPair] {
        baselineSessions.flatMap { session in
            session.rounds.indices.dropLast().compactMap { index -> AdjustmentPair? in
                let next = index + 1
                guard Self.exclusion(session, round: index) == nil,
                      Self.continuous(session, index: next),
                      let pause = session.rounds[index].adjustment, pause.isFinite, pause >= 0 else { return nil }
                return AdjustmentPair(session: session, round: index + 1, adjustment: pause,
                                      practice: session.rounds[next].practice, outcome: Self.outcome(session, index: next))
            }
        }
    }

    private static func continuous(_ session: TrainingTimeline, index: Int) -> Bool {
        guard session.condition?.comparable == true, session.rounds.indices.contains(index) else { return false }
        let round = session.rounds[index]
        return !round.interrupted && (session.changedFromRound ?? Int.max) > index &&
            round.practice.isFinite && round.practice > 0 &&
            !(session.approximateEnd && index == session.rounds.count - 1 && round.adjustment == nil)
    }

    private static func outcome(_ session: TrainingTimeline, index: Int) -> String {
        if session.rounds[index].adjustment != nil { return "主动停下" }
        if session.resolvedReview.event?.round == index + 1 { return "事件结束" }
        return "普通结束"
    }

    static func previousMatch(for current: TrainingTimeline, in history: [TrainingTimeline]) -> TrainingTimeline? {
        guard continuous(current, index: 0) else { return nil }
        let ending = outcome(current, index: 0)
        return history.filter {
            $0.started < current.started && $0.phase == .finished && $0.condition == current.condition &&
            continuous($0, index: 0) && outcome($0, index: 0) == ending
        }.max {
            if $0.started != $1.started { return $0.started < $1.started }
            return $0.id.uuidString > $1.id.uuidString
        }
    }
}

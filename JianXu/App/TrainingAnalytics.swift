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

    static func values(_ sessions: [TrainingTimeline], round: Int) -> [Double] {
        sessions.compactMap { exclusion($0, round: round) == nil ? $0.rounds[round].practice : nil }
    }
}

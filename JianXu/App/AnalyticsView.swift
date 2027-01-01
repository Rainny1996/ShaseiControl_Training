import SwiftUI
import Charts

struct AnalyticsView: View {
    let entries: [LibrarySnapshot.Entry]
    @State private var condition: PracticeCondition?
    @State private var windowSize = 5
    @State private var round = 0

    var body: some View {
        let analysis = TrainingAnalytics(entries: entries, condition: condition)
        let baseline = analysis.baselineSessions
        let windows = analysis.windows(size: windowSize)
        List {
            Section("概览") {
                LabeledContent("正式训练", value: "\(analysis.sessions.count) 场")
                LabeledContent("私人活动", value: "\(entries.filter { $0.activity != nil }.count) 场")
                LabeledContent("全部事件", value: "\(entries.flatMap(\.events).count) 次")
            }
            Section("第一轮主动停下前的练习") {
                Picker("基准条件", selection: $condition) {
                    Text("自动选择").tag(PracticeCondition?.none)
                    ForEach(PracticeCondition.allCases.filter(\.comparable), id: \.self) {
                        Text($0.rawValue).tag(Optional($0))
                    }
                }
                Text(analysis.condition.rawValue + " · 秒").font(.footnote)
                let valid = baseline.filter { TrainingAnalytics.exclusion($0, round: 0) == nil }
                if valid.isEmpty { Text("暂无可比记录") }
                else {
                    Chart(valid) { session in
                        PointMark(x: .value("日期", session.started), y: .value("秒", session.rounds[0].practice))
                    }.frame(height: 170)
                }
                Picker("每组场次", selection: $windowSize) {
                    Text("5 场").tag(5)
                    Text("10 场").tag(10)
                }
                comparison(recent: windows.recent, previous: windows.previous)
            }
            if let maximum = baseline.map({ $0.rounds.count }).max(), maximum > 0 {
                Section("轮次与事件") {
                    Picker("轮次", selection: $round) {
                        ForEach(0..<maximum, id: \.self) { Text("第 \($0 + 1) 轮").tag($0) }
                    }
                    let entered = baseline.filter { $0.rounds.indices.contains(round) }
                    let values = TrainingAnalytics.values(entered, round: round)
                    let events = entered.filter { $0.resolvedReview.event?.round == round + 1 }
                    LabeledContent("进入", value: "\(entered.count) / \(baseline.count) 场")
                    LabeledContent("有效样本", value: "\(values.count) / \(entered.count) 场")
                    LabeledContent("已记录事件", value: "\(events.count) 次")
                    if values.count >= 3, let median = TrainingAnalytics.median(values) {
                        LabeledContent("练习时长中位数", value: TrainingScreen.duration(median))
                    }
                }
            }
        }
        .navigationTitle("分析")
    }

    private func comparison(recent: [TrainingTimeline], previous: [TrainingTimeline]) -> some View {
        let current = TrainingAnalytics.values(recent, round: 0)
        let earlier = TrainingAnalytics.values(previous, round: 0)
        return VStack(alignment: .leading, spacing: 8) {
            Text("近期 \(current.count)/\(recent.count) 场 · 前组 \(earlier.count)/\(previous.count) 场")
            if recent.count == windowSize, previous.count == windowSize,
               current.count >= 3, earlier.count >= 3,
               let a = TrainingAnalytics.median(current), let b = TrainingAnalytics.median(earlier) {
                Text("近期 \(TrainingScreen.duration(a)) · 前组 \(TrainingScreen.duration(b))")
                Text("差值 \((a - b).formatted(.number.precision(.fractionLength(0...1)))) 秒")
            } else {
                Text("每组需满 \(windowSize) 场，且各有至少 3 条有效样本，才显示差值。")
                    .foregroundStyle(.secondary)
            }
            DisclosureGroup("样本明细") {
                ForEach(recent + previous) { session in
                    LabeledContent(session.started.formatted(date: .numeric, time: .shortened),
                                   value: TrainingAnalytics.exclusion(session, round: 0) ??
                                    TrainingScreen.duration(session.rounds[0].practice))
                }
            }
        }
        .font(.subheadline)
    }
}

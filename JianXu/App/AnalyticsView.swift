import SwiftUI
import Charts
import UniformTypeIdentifiers

private struct ExportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.commaSeparatedText, .pdf]
    let data: Data
    let type: UTType
    init(data: Data, type: UTType) { self.data = data; self.type = type }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data(); type = .data }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct AnalyticsView: View {
    let entries: [LibrarySnapshot.Entry]
    @State private var condition: PracticeCondition?
    @State private var windowSize = 5
    @State private var round = 0
    @State private var reportPeriod: TrainingAnalytics.ReportPeriod = .week
    @State private var exportDocument: ExportDocument?
    @State private var exporting = false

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
            periodReport(TrainingAnalytics.report(entries: entries, period: reportPeriod))
            exportSection
            privateActivitySection
            timelineSection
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
            adjustmentSection(analysis.adjustmentPairs)
            eventSection(analysis.sessions)
        }
        .navigationTitle("分析")
        .fileExporter(isPresented: $exporting, document: exportDocument,
                      contentType: exportDocument?.type ?? .data,
                      defaultFilename: exportDocument?.type == .pdf ? "JianXu-report.pdf" : "JianXu-report.csv") { _ in
            exportDocument = nil
        }
    }

    private var exportSection: some View {
        Section("脱敏导出") {
            Text("仅导出日期、记录类型、时长和事件数量，不包含备注、配置名或健康数据。")
                .font(.footnote).foregroundStyle(.secondary)
            Button("导出 CSV") {
                exportDocument = ExportDocument(data: TrainingExport.csv(entries: entries), type: .commaSeparatedText)
                exporting = true
            }
            Button("导出 PDF") {
                exportDocument = ExportDocument(data: TrainingExport.pdf(entries: entries), type: .pdf)
                exporting = true
            }
        }
    }

    private func periodReport(_ report: TrainingAnalytics.PeriodReport) -> some View {
        Section("\(report.period.rawValue)报告") {
            Picker("报告范围", selection: $reportPeriod) {
                ForEach(TrainingAnalytics.ReportPeriod.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            LabeledContent("记录", value: "\(report.allCount) 条")
            LabeledContent("训练", value: "\(report.trainingCount) 场")
            LabeledContent("私人活动", value: "\(report.privateActivityCount) 场")
            LabeledContent("事件", value: "\(report.eventCount) 次")
            if let median = report.trainingMedian {
                LabeledContent("有效训练中位数", value: TrainingScreen.duration(median))
            } else {
                Text("当前范围暂无有效训练样本").foregroundStyle(.secondary)
            }
        }
    }

    private var privateActivitySection: some View {
        let report = TrainingAnalytics.report(entries: entries, period: reportPeriod)
        return Section("私人活动分析 · \(report.privateActivityCount) 场") {
            if report.privateActivityCount == 0 {
                Text("当前范围暂无私人活动记录").foregroundStyle(.secondary)
            } else {
                ForEach(ActivityKind.allCases, id: \.self) { kind in
                    LabeledContent(kind.rawValue, value: "\(report.privateByKind[kind, default: 0]) 场")
                }
                LabeledContent("私人事件", value: "\(report.privateEvents) 次")
            }
        }
    }

    private var timelineSection: some View {
        let rows = TrainingAnalytics.timeline(entries: entries, period: reportPeriod)
        return Section("综合时间线 · \(reportPeriod.rawValue)") {
            if rows.isEmpty {
                Text("当前范围暂无记录").foregroundStyle(.secondary)
            } else {
                ForEach(rows) { row in
                    LabeledContent(row.title, value: row.date.formatted(date: .numeric, time: .shortened))
                }
            }
        }
    }

    private func adjustmentSection(_ pairs: [TrainingAnalytics.AdjustmentPair]) -> some View {
        Section("调节与下一轮 · \(pairs.count) 对") {
            if pairs.isEmpty { Text("暂无连续、同条件的配对") }
            else {
                Chart(pairs) { pair in
                    PointMark(x: .value("调节秒数", pair.adjustment), y: .value("下一轮练习秒数", pair.practice))
                        .foregroundStyle(by: .value("结局", pair.outcome))
                        .symbol(by: .value("结局", pair.outcome))
                }
                .chartXAxisLabel("调节（秒）").chartYAxisLabel("下一轮练习（秒）")
                .frame(height: 190)
                DisclosureGroup("配对明细") {
                    ForEach(pairs) { pair in
                        Text("\(pair.session.started.formatted(date: .numeric, time: .omitted)) · 第 \(pair.round) 轮 → 第 \(pair.round + 1) 轮 · \(TrainingScreen.duration(pair.adjustment)) → \(TrainingScreen.duration(pair.practice)) · \(pair.outcome)")
                    }
                }
            }
        }
    }

    private func eventSection(_ sessions: [TrainingTimeline]) -> some View {
        let reviews = sessions.map(\.resolvedReview).filter { $0.event != nil }
        return Section("正式训练事件 · \(reviews.count) 次") {
            if reviews.isEmpty { Text("暂无正式训练事件") }
            else {
                distribution("阶段", reviews.map { $0.event?.stage ?? "" })
                distribution("意愿与时机", reviews.map {
                    ($0.intention.isEmpty ? "未填意愿" : $0.intention) + " · " + ($0.timing.isEmpty ? "未填时机" : $0.timing)
                })
                distribution("觉察", reviews.map(\.awareness))
                distribution("尝试", reviews.map(\.attempt))
                distribution("控制余地", reviews.map(\.margin))
                distribution("轮次", reviews.map { review in
                    review.event?.round.map { "第 \($0) 轮" } ?? "未知轮次"
                })
            }
        }
    }

    private func distribution(_ title: String, _ values: [String]) -> some View {
        let counts = Dictionary(grouping: values) { $0.isEmpty ? "未填" : $0 }.mapValues(\.count)
        return DisclosureGroup(title) {
            ForEach(counts.keys.sorted(), id: \.self) { key in
                let count = counts[key, default: 0]
                LabeledContent(key, value: "\(count)/\(values.count)")
            }
        }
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
                if let percentage = TrainingAnalytics.percentageChange(from: b, to: a) {
                    Text("相对前组 \(percentage.formatted(.number.precision(.fractionLength(0...1))))%")
                } else {
                    Text("相对前组：前组中位数为 0，无法计算百分比")
                        .foregroundStyle(.secondary)
                }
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

import SwiftUI

struct TrainingQuestions: View {
    @Binding var training: TrainingTimeline
    let items: [JournalItem]

    private var review: Binding<TrainingReview> {
        Binding(get: { training.resolvedReview }, set: { training.updateReview($0) })
    }

    private func changeAnswer(_ answer: EventAnswer) {
        var next = training.resolvedReview
        guard next.answer != answer else { return }
        next.answer = answer
        if answer == .occurred {
            next.reason = ""
            next.event = PersonalEvent(moment: JournalMoment(training.endedAt ?? training.started, .estimate),
                                       source: "个人训练", round: training.rounds.count, stage: training.lastStage)
        } else {
            next = TrainingReview(answer: answer, background: next.background, recalled: next.recalled)
        }
        training.updateReview(next)
    }

    var body: some View {
        Picker("个人事件", selection: Binding(get: { training.resolvedReview.answer }, set: changeAnswer)) {
            ForEach(EventAnswer.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
        if training.resolvedReview.answer == .occurred {
            ChoiceField(title: "当时想结束吗", choice: review.intention,
                        options: ["已决定", "想继续", "无计划", "说不清"])
            ChoiceField(title: "实际时机", choice: review.timing,
                        options: ["偏早", "符合", "偏晚", "无时间预期", "说不清"])
            Picker("事件精度", selection: Binding(
                get: { training.resolvedReview.event?.moment.precision ?? .stage },
                set: { training.updateEventPrecision($0) }
            )) {
                ForEach(JournalMoment.Precision.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            DisclosureGroup("补充当时感受") {
                ChoiceField(title: "察觉", choice: review.awareness,
                            options: ["较早", "临近", "事前没有", "记不清"])
                ChoiceField(title: "尝试", choice: review.attempt,
                            options: ["已停", "来不及", "未尝试", "记不清"])
                ChoiceField(title: "余地", choice: review.margin,
                            options: ["仍有", "吃力", "没有", "未知"])
            }
            BoundaryCorrection(training: $training)
        } else if training.resolvedReview.answer == .none {
            ChoiceField(title: "结束原因", choice: review.reason,
                        options: ["主动完成", "疲劳", "不适", "外界打断", "其他"])
        }
        if let spans = training.interruptionLog, !spans.isEmpty {
            DisclosureGroup("补记中断期间的练习") {
                ForEach(spans.indices, id: \.self) { index in
                    InterruptionEstimate(training: $training, index: index, span: spans[index])
                }
            }
        }
        DisclosureGroup("逐轮补评") {
            ForEach(training.rounds.indices, id: \.self) { index in
                if training.rounds[index].adjustment != nil {
                    Picker("第 \(index + 1) 轮", selection: Binding(
                        get: { training.rounds[index].feeling },
                        set: { training.recall($0, index: index) }
                    )) {
                        Text("未填写").tag(TrainingTimeline.Feeling?.none)
                        ForEach(TrainingTimeline.Feeling.allCases, id: \.self) { option in
                            Text(option.rawValue).tag(Optional(option))
                        }
                    }
                }
            }
        }
        BackgroundFields(background: review.background, items: items)
    }
}

private struct InterruptionEstimate: View {
    @Binding var training: TrainingTimeline
    let index: Int
    let span: DateInterval
    @State private var input = ""

    var body: some View {
        let saved = training.estimatedPracticeByInterruption?[index] ?? 0
        let maximum = Int(span.duration)
        VStack(alignment: .leading) {
            Text("第 \(index + 1) 次中断 · \(maximum) 秒 · 已补约 \(saved) 秒")
            TextField("实际练习秒数，填 0 可清除", text: $input).keyboardType(.numberPad)
            if let seconds = Int(input), (0...maximum).contains(seconds) {
                Text("补记后有效总时长约 " + TrainingScreen.duration(training.reviewSeconds + Double(seconds - saved)))
                Button("确认补记") {
                    if training.setEstimatedPractice(seconds, interruption: index) { input = "" }
                }
            } else if !input.isEmpty { Text("请输入 0 至 \(maximum) 的整数。") }
        }
    }
}

private struct BoundaryCorrection: View {
    @Binding var training: TrainingTimeline
    @State private var round = 0
    @State private var adjustment = false
    @State private var seconds = ""
    @State private var estimated = true

    private var corrected: TrainingTimeline? {
        guard let value = Double(seconds) else { return nil }
        var next = training
        do {
            try next.correctBoundary(round: round, adjustment: adjustment, seconds: value, estimated: estimated)
            return next
        } catch { return nil }
    }

    var body: some View {
        DisclosureGroup("修正事件与结束位置") {
            Picker("轮次", selection: $round) {
                ForEach(training.rounds.indices, id: \.self) { index in
                    Text("第 \(index + 1) 轮").tag(index)
                }
            }
            Picker("阶段", selection: $adjustment) {
                Text("练习").tag(false)
                Text("调节").tag(true)
            }
            TextField("进入该阶段后多少秒", text: $seconds).keyboardType(.decimalPad)
            Toggle("估计时间", isOn: $estimated)
            if let next = corrected {
                let delta = Int((training.effectiveSeconds - next.effectiveSeconds).rounded())
                Text("修正后 \(next.rounds.count) 轮，排除末尾 \(delta) 秒及之后的边界。")
                Button("确认修正") {
                    training = next
                    seconds = ""
                }
            } else if !seconds.isEmpty {
                Text("请核对该轮阶段与实际秒数。").foregroundStyle(.secondary)
            }
        }
    }
}

private struct StageEditor: View {
    @Binding var training: TrainingTimeline
    @State private var index = 0
    @State private var adjustment = false
    @State private var input = ""

    private var preview: TrainingTimeline? {
        guard let value = Double(input) else { return nil }
        var copy = training
        do {
            try copy.moveBoundary(round: index, adjustment: adjustment, seconds: value)
            return copy
        } catch { return nil }
    }

    var body: some View {
        DisclosureGroup("修正停下或继续时间") {
            Picker("轮次", selection: $index) {
                ForEach(training.rounds.indices, id: \.self) { i in
                    Text("第 \(i + 1) 轮").tag(i)
                }
            }
            Picker("操作", selection: $adjustment) {
                Text("停下来").tag(false)
                Text("继续").tag(true)
            }
            TextField(adjustment ? "调节了多少秒后继续" : "练习了多少秒后停下", text: $input)
                .keyboardType(.decimalPad)
            if let next = preview {
                let after = adjustment ? next.rounds[index + 1].practice : next.rounds[index].adjustment ?? 0
                Text("相邻的下一段将为 \(TrainingScreen.duration(after))，总时长不变。")
                Button("应用到预览") { training = next; input = "" }
            } else if !input.isEmpty {
                Text("请核对秒数。只能移动两个连续、未中断阶段之间的边界。")
            }
        }
    }
}

struct JournalEditor: View {
    let original: LibrarySnapshot.Entry
    let existing: Bool
    let items: [JournalItem]
    let commit: JournalCommit
    @State private var entry: LibrarySnapshot.Entry
    @State private var preview = false
    @State private var discard = false

    init(entry: LibrarySnapshot.Entry, existing: Bool, items: [JournalItem], commit: @escaping JournalCommit) {
        self.original = entry
        self.existing = existing
        self.items = items
        self.commit = commit
        _entry = State(initialValue: entry)
    }

    private var candidate: LibrarySnapshot.Entry {
        var result = entry
        if var activity = entry.activity {
            for index in activity.events.indices {
                activity.events[index].source = activity.title
                if let time = activity.events[index].moment.instant, !activity.splits.isEmpty {
                    activity.events[index].round = 1 + activity.splits.filter { $0 <= time }.count
                }
            }
            result.activity = activity
            result.title = activity.title
            result.date = activity.start.calendarDate
        }
        if let event = entry.standalone { result.date = event.moment.calendarDate }
        if let training = entry.training { result.date = training.started }
        return result
    }

    var body: some View {
        Form {
            if let activity = Binding($entry.activity) {
                ActivityFields(activity: activity, items: items)
            } else if let standalone = Binding($entry.standalone) {
                MomentFields(label: "事件日期", moment: standalone.moment)
            } else if let training = Binding($entry.training) {
                Section("训练记录") {
                    TextField("配置名称", text: Binding(get: { training.wrappedValue.configuration }, set: {
                        training.wrappedValue.configuration = $0
                        training.wrappedValue.customConfigurationLabel = true
                    }))
                    DatePicker("开始时间", selection: Binding(
                        get: { training.wrappedValue.started },
                        set: { training.wrappedValue.moveStart(to: $0) }
                    ), in: ...Date())
                    StageEditor(training: training)
                    TrainingQuestions(training: training, items: items)
                }
            }
            if let validation = candidate.activity?.validation {
                Text(validation).foregroundStyle(.red)
            }
            Section {
                Button(existing ? "预览修正" : "保存记录") {
                    if existing { preview = true }
                    else { commit(.save(candidate, editing: false), nil) }
                }
                .accessibilityIdentifier("save-journal")
                .disabled(candidate.activity?.validation != nil || candidate == original && existing ||
                          candidate.training?.configuration.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true)
                if !existing, entry.activity?.live == true {
                    Button("丢弃本次", role: .destructive) { discard = true }
                }
            }
        }
        .navigationTitle(existing ? "修正记录" : "核对记录")
        .scrollDismissesKeyboard(.interactively)
        .alert("确认修正？", isPresented: $preview) {
            Button("保存修正") { commit(.save(candidate, editing: true), nil) }
            Button("取消", role: .cancel) {}
        } message: {
            Text(original.summary + "\n→ " + candidate.summary + "\n所属周（周一）\(original.week) → \(candidate.week)\n原记录保留在修正历史。")
        }
        .confirmationDialog("丢弃本次活动？", isPresented: $discard, titleVisibility: .visible) {
            if let activity = entry.activity {
                if !activity.events.isEmpty {
                    Button("只保留事件时间") { commit(.discard(activity, keepEvents: true), nil) }
                        .disabled(activity.validation != nil)
                }
                Button("全部丢弃", role: .destructive) { commit(.discard(activity, keepEvents: false), nil) }
            }
        }
    }
}

private extension LibrarySnapshot.Entry {
    var summary: String {
        var text = title + " · " + moment.label + " · \(events.count) 次事件"
        if let training {
            text += " · \(training.configuration) · \(training.rounds.count) 轮 · \(Int(training.reviewSeconds)) 秒"
            if training.estimatedPractice > 0 { text += "（含估计练习 \(training.estimatedPractice) 秒）" }
            text += comparable ? " · 首轮可比" : " · 首轮单列"
        }
        if let activity, let end = activity.end, let total = activity.elapsed(at: end) {
            text += " · \(Int(total)) 秒"
        }
        return text
    }
}

struct JournalHistory: View {
    let library: LibrarySnapshot
    let navigate: (JournalDestination) -> Void
    let commit: JournalCommit
    @State private var filters = HistoryFilters()
    @State private var timeline = false
    @State private var removal: LibrarySnapshot.Entry?

    private var rows: [LibrarySnapshot.Entry] {
        library.entries.filter { filters.matches($0, catalog: library.items ?? []) }.sorted { $0.date > $1.date }
    }

    var body: some View {
        List {
            Picker("历史视图", selection: $timeline) {
                Text("活动记录").tag(false)
                Text("事件时间线").tag(true)
            }.pickerStyle(.segmented)
            DisclosureGroup("搜索与筛选") {
                HistoryFilterFields(filters: $filters, items: library.items ?? [])
            }
            if timeline {
                let events = rows.flatMap(\.events).sorted { $0.moment.calendarDate > $1.moment.calendarDate }
                if events.isEmpty { Text("暂无匹配事件") }
                ForEach(events) { event in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(event.moment.label)
                        Text(event.source).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } else {
                if rows.isEmpty { Text("暂无匹配记录") }
                ForEach(rows) { row in
                    DisclosureGroup {
                        JournalDetails(row: row, library: library)
                        Button("修正记录") { navigate(.edit(row, existing: true)) }
                        if row.training != nil {
                            Button("补记后续活动") { navigate(.create(row.background)) }
                        }
                        Button("删除记录", role: .destructive) { removal = row }
                    } label: {
                        HStack {
                            Text(row.title).accessibilityIdentifier("history-title-" + row.title)
                            Spacer()
                            Text(row.date, style: .date).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .navigationTitle("历史")
        .confirmationDialog("删除记录？", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { row in
            if row.standalone == nil && !row.events.isEmpty {
                Button("只保留事件时间") { commit(.remove(row.id, keepEvents: true), nil) }
            }
            Button("全部删除", role: .destructive) { commit(.remove(row.id, keepEvents: false), nil) }
        } message: { row in
            Text(row.summary + "\n将清除原始记录和修正历史，已有外部副本仍保留。")
        }
    }
}

private struct JournalDetails: View {
    let row: LibrarySnapshot.Entry
    let library: LibrarySnapshot

    var body: some View {
        Text(row.moment.label)
        if let training = row.training {
            Text(training.configuration)
            Text((training.approximateEnd || training.estimatedPractice > 0 ? "有效总时长约 " : "有效总时长 ") + TrainingScreen.duration(training.reviewSeconds))
            if training.estimatedPractice > 0 { Text("含中断期间补记练习约 \(training.estimatedPractice) 秒") }
            Text("第 \(training.rounds.count) 轮 · \(training.lastStage)结束")
            if let changes = training.changedFromRound {
                Text("第 \(changes + 1) 轮起条件变化")
            }
            if training.totalInterruption > 0 {
                DisclosureGroup("中断共 " + TrainingScreen.duration(training.totalInterruption)) {
                    ForEach(training.interruptionLog ?? [], id: \.self) { span in
                        Text(span.start.formatted() + " → " + span.end.formatted())
                    }
                }
            }
            ForEach(training.rounds.indices, id: \.self) { index in
                let round = training.rounds[index]
                DisclosureGroup("第 \(index + 1) 轮 · " + TrainingScreen.duration(round.practice)) {
                    if let adjustment = round.adjustment {
                        let estimated = training.approximateEnd && index == training.rounds.count - 1
                        Text((estimated ? "调节约 " : "调节 ") + TrainingScreen.duration(adjustment))
                    }
                    if let feeling = round.feeling { Text(feeling.rawValue) }
                    if training.review?.recalled.contains(index) == true { Text("事后回忆") }
                    if round.interrupted { Text("中断影响") }
                }
            }
            ReviewAnswers(review: training.resolvedReview)
            if let health = training.health {
                DisclosureGroup("健康背景") {
                    if let date = health.captured { Text(date.formatted()) }
                    ForEach(HealthContext.fields, id: \.self) { key in
                        if let value = health.values[key] {
                            LabeledContent(key, value: value + (health.manual.contains(key) ? " · 手填" : " · 健康"))
                        }
                    }
                }
            }
            ReminderReport(training: training)
        }
        if let activity = row.activity {
            if let end = activity.end, let seconds = activity.elapsed(at: end) {
                Text("有效时长 " + TrainingScreen.duration(seconds))
                if !activity.splits.isEmpty {
                    let limits = activity.splits + [end]
                    ForEach(limits.indices, id: \.self) { i in
                        let start = i == 0 ? activity.start.calendarDate : limits[i - 1]
                        let duration = (activity.elapsed(at: limits[i]) ?? 0) - (activity.elapsed(at: start) ?? 0)
                        Text("第 \(i + 1) 轮 · " + TrainingScreen.duration(duration))
                    }
                }
                if !activity.away.isEmpty {
                    DisclosureGroup("离屏 \(activity.away.count) 次") {
                        ForEach(activity.away.indices, id: \.self) { index in
                            let span = activity.away[index]
                            Text(span.start.formatted() + " → " + (span.end?.formatted() ?? "未知"))
                        }
                    }
                }
            } else { Text("事后补记 · 时长未记录") }
        }
        if row.standalone == nil {
            Text(row.events.isEmpty ? "事件 · " + row.answer.rawValue : "事件 \(row.events.count) 次")
            if row.moment.precision == .exact {
                Text(library.interval(before: row.date, excluding: row.id)).font(.footnote)
            }
        }
        ForEach(row.events) { event in
            Text(event.moment.label)
            if let round = event.round { Text("第 \(round) 轮 " + (event.stage ?? "")) }
            if let mark = event.markedAt, let actual = event.moment.instant, mark > actual {
                Text("标记晚 \(Int(mark.timeIntervalSince(actual).rounded())) 秒")
            }
        }
        context
        if let revisions = row.revisions, !revisions.isEmpty {
            DisclosureGroup("修正历史（\(revisions.count)）") {
                ForEach(revisions.indices, id: \.self) { index in
                    let earlier = revisions[index]
                    DisclosureGroup(index == 0 ? "原始记录" : "第 \(index) 次修正") {
                        Text(earlier.summary)
                        Text("事件 · " + earlier.answer.rawValue)
                        ForEach(earlier.events) { Text($0.moment.label) }
                        if let training = earlier.training {
                            ReviewAnswers(review: training.resolvedReview)
                            Text(training.configuration)
                        }
                        let tags = earlier.background.tagNames(in: library.items ?? [])
                        if !tags.isEmpty { Text(tags) }
                        if !earlier.background.note.isEmpty { Text(earlier.background.note) }
                        if let date = earlier.editedAt { Text(date.formatted()) }
                    }
                }
                if let date = row.editedAt { Text("最近修正 " + date.formatted()) }
            }
        }
    }

    @ViewBuilder private var context: some View {
        let info = row.background
        let names = (library.items ?? []).filter { info.items.contains($0.id) }.map(\.name)
        let tags = info.tagNames(in: library.items ?? [])
        let values = [info.lubricant, info.external, info.posture, info.environment, tags, info.note] + names
        if values.contains(where: { !$0.isEmpty }) {
            Text(values.filter { !$0.isEmpty }.joined(separator: " · "))
        }
    }
}

private struct ReviewAnswers: View {
    let review: TrainingReview

    var body: some View {
        if !review.intention.isEmpty { LabeledContent("意愿", value: review.intention) }
        if !review.timing.isEmpty { LabeledContent("时机", value: review.timing) }
        if !review.reason.isEmpty { LabeledContent("原因", value: review.reason) }
        if !review.awareness.isEmpty { LabeledContent("察觉", value: review.awareness) }
        if !review.attempt.isEmpty { LabeledContent("尝试", value: review.attempt) }
        if !review.margin.isEmpty { LabeledContent("余地", value: review.margin) }
    }
}

private struct HistoryFilters {
    var search = ""
    var type = ""
    var mode = ""
    var outcome = ""
    var lubricant = ""
    var item: UUID?
    var range = 0
    var from = Date()
    var through = Date()
    var interrupted = false
    var configuration = ""
    var posture = ""
    var external = ""
    var tag = ""
    var comparable = false
    var ending = ""

    func matches(_ row: LibrarySnapshot.Entry, catalog: [JournalItem]) -> Bool {
        let calendar = Calendar.current
        if range > 0, let earliest = calendar.date(byAdding: .day, value: 1 - range, to: calendar.startOfDay(for: Date())),
           row.date < earliest { return false }
        if range == -1 && (row.date < calendar.startOfDay(for: from)
            || calendar.compare(row.date, to: through, toGranularity: .day) == .orderedDescending) { return false }
        if !type.isEmpty && row.title != type { return false }
        if !mode.isEmpty {
            let source = row.standalone != nil ? "独立保留" : row.activity?.live == false ? "补记" : "实时"
            if source != mode { return false }
        }
        if !outcome.isEmpty && row.answer.rawValue != outcome { return false }
        let info = row.background
        if !lubricant.isEmpty && info.lubricant != lubricant { return false }
        if let item, !info.items.contains(item) { return false }
        if interrupted && row.training?.rounds.contains(where: \.interrupted) != true { return false }
        if comparable && !row.comparable { return false }
        if !ending.isEmpty && ending != row.training?.ending?.rawValue { return false }
        if !configuration.isEmpty && row.training?.configuration != configuration { return false }
        if !posture.isEmpty && !info.posture.localizedCaseInsensitiveContains(posture) { return false }
        if !external.isEmpty && !info.external.localizedCaseInsensitiveContains(external) { return false }
        let names = info.tagNames(in: catalog)
        if !tag.isEmpty && !names.localizedCaseInsensitiveContains(tag) { return false }
        let fields = [row.training?.configuration ?? "", names, info.note, info.external, info.environment, info.posture]
        return search.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(search) }
    }
}

private struct HistoryFilterFields: View {
    @Binding var filters: HistoryFilters
    let items: [JournalItem]

    var body: some View {
        TextField("配置、标签、姿势、外部内容或备注", text: $filters.search)
        Picker("日期", selection: $filters.range) {
            Text("全部").tag(0)
            ForEach([7, 30, 90], id: \.self) { Text("最近 \($0) 天").tag($0) }
            Text("自定义").tag(-1)
        }
        if filters.range == -1 {
            DatePicker("从", selection: $filters.from, displayedComponents: .date)
            DatePicker("至", selection: $filters.through, displayedComponents: .date)
        }
        select("类型", $filters.type, ["个人训练", "个人活动", "双人活动", "独立事件"])
        select("方式", $filters.mode, ["实时", "补记", "独立保留"])
        select("事件", $filters.outcome, EventAnswer.allCases.map(\.rawValue))
        select("润滑", $filters.lubricant, ["有", "无"])
        Picker("物品", selection: $filters.item) {
            Text("全部").tag(UUID?.none)
            ForEach(items.filter { !$0.isTag }) { Text($0.name).tag(Optional($0.id)) }
        }
        Toggle("仅看中断训练", isOn: $filters.interrupted)
        Toggle("仅看首轮可比训练", isOn: $filters.comparable)
        select("训练结束", $filters.ending, [TrainingTimeline.Ending.marked.rawValue, TrainingTimeline.Ending.ordinary.rawValue])
        TextField("配置全名", text: $filters.configuration)
        TextField("姿势", text: $filters.posture)
        TextField("外部内容", text: $filters.external)
        TextField("标签", text: $filters.tag)
        Button("清空筛选") { filters = HistoryFilters() }
    }

    private func select(_ title: String, _ value: Binding<String>, _ options: [String]) -> some View {
        Picker(title, selection: value) {
            Text("全部").tag("")
            ForEach(options, id: \.self) { Text($0).tag($0) }
        }
    }
}

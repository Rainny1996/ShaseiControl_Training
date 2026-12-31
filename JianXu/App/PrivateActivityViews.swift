import SwiftUI

enum JournalDestination {
    case create(ActivityBackground?)
    case live(PrivateActivity, confirm: Bool)
    case edit(LibrarySnapshot.Entry, existing: Bool)
    case items
}

typealias JournalCommit = (JournalChange, JournalDestination?) -> Void

struct ActivityStart: View {
    let followUp: ActivityBackground?
    let timerAvailable: Bool
    let navigate: (JournalDestination) -> Void
    let commit: JournalCommit
    @State private var kind: ActivityKind?
    @State private var copyBackground = false

    var body: some View {
        Form {
            Section("活动类型") {
                ForEach(ActivityKind.allCases, id: \.self) { option in
                    Button {
                        kind = option
                    } label: {
                        Label(option.rawValue, systemImage: kind == option ? "checkmark.circle.fill" : "circle")
                    }
                    .accessibilityIdentifier(option == .solo ? "private-solo" : "private-partner")
                }
            }
            if followUp != nil { Toggle("沿用物品、姿势与环境", isOn: $copyBackground) }
            Section {
                Button {
                    guard let kind else { return }
                    let draft = PrivateActivity(kind: kind, live: true)
                    commit(.checkpoint(draft), .live(draft, confirm: false))
                } label: { Label("开始实时计时", systemImage: "timer") }
                    .disabled(!timerAvailable || followUp != nil)
                Button {
                    guard let kind else { return }
                    var item = PrivateActivity(kind: kind, live: false)
                    if let followUp, copyBackground {
                        item.background.items = followUp.items
                        item.background.posture = followUp.posture
                        item.background.environment = followUp.environment
                    }
                    navigate(.edit(.init(activity: item), existing: false))
                } label: { Label("事后补记", systemImage: "calendar.badge.plus") }
                    .accessibilityIdentifier("private-backfill")
            } footer: {
                Text(timerAvailable ? "实时计时默认无声。补记可只填日期。" : "已有计时草稿，处理后才能新开计时。")
            }.disabled(kind == nil)
            Button("物品与标签管理") { navigate(.items) }
        }
        .navigationTitle(followUp == nil ? "私人记录" : "补记后续活动")
    }
}

struct PrivateTimer: View {
    let activity: PrivateActivity
    let confirm: Bool
    let commit: JournalCommit
    @State private var endTime = Date()
    @State private var discard = false

    var body: some View {
        List {
            Section {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    VStack(spacing: 10) {
                        Text(activity.paused ? "已手动暂停" : "计时中").foregroundStyle(.secondary)
                        Text(TrainingScreen.duration(activity.elapsed(at: context.date) ?? 0))
                            .font(.system(size: 50, weight: .medium, design: .rounded).monospacedDigit())
                            .minimumScaleFactor(0.6).lineLimit(1)
                        Text("已标记 \(activity.events.count) 次")
                    }.frame(maxWidth: .infinity).padding(.vertical)
                }
            }
            if confirm {
                Section("确认离开期间的计时") {
                    Text("已计入离开期间的时间，手动暂停除外。若已结束，请核对结束时刻。")
                    Button("确认并返回计时") { update { $0.returnAt(Date()) } }
                    DatePicker("实际结束", selection: $endTime, in: ...Date())
                    Button("按所选时间收尾") { finish(endTime) }
                        .disabled(endTime < activity.start.calendarDate || endTime < (activity.splits.last ?? .distantPast)
                                  || endTime < (activity.pauses.last?.end ?? activity.pauses.last?.start ?? .distantPast))
                }
            } else {
                Section {
                    Button {
                        update { $0.appendEvent(at: JournalMoment(Date()), marked: true) }
                    } label: {
                        Label("标记一次事件", systemImage: "flag.fill")
                            .frame(maxWidth: .infinity, minHeight: 52)
                    }.buttonStyle(.borderedProminent).disabled(activity.paused)
                    Button(activity.paused ? "继续计时" : "手动暂停") {
                        update { $0.togglePause(at: Date()) }
                    }
                    Button("分轮 · 开始第 \(activity.splits.count + 2) 轮") {
                        update { $0.splits.append(Date()) }
                    }.disabled(activity.paused)
                    Button("结束并核对") { finish(Date()) }
                }
            }
            if !activity.events.isEmpty {
                Section("本次事件") {
                    ForEach(activity.events) { Text($0.moment.label) }
                    Button("撤销最近一次标记") {
                        update {
                            $0.events.removeLast()
                            if $0.events.isEmpty { $0.answer = .unknown }
                        }
                    }
                }
            }
            Button("丢弃本次", role: .destructive) { discard = true }
        }
        .navigationTitle(activity.title)
        .confirmationDialog("丢弃本次活动？", isPresented: $discard, titleVisibility: .visible) {
            if !activity.events.isEmpty {
                Button("只保留事件时间") { commit(.discard(activity, keepEvents: true), nil) }
            }
            Button("全部丢弃", role: .destructive) { commit(.discard(activity, keepEvents: false), nil) }
        }
    }

    private func update(_ change: (inout PrivateActivity) -> Void) {
        var draft = activity
        change(&draft)
        commit(.checkpoint(draft), .live(draft, confirm: false))
    }

    private func finish(_ date: Date) {
        var draft = activity
        draft.finish(at: date)
        commit(.checkpoint(draft), .edit(.init(activity: draft), existing: false))
    }
}

struct MomentFields: View {
    let label: String
    @Binding var moment: JournalMoment
    var fixedPrecision = false

    var body: some View {
        if !fixedPrecision {
            Picker("时间精度", selection: Binding(
                get: { moment.precision },
                set: { next in
                    let day = moment.calendarDate
                    let date = moment.instant ?? Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: day) ?? day
                    moment = JournalMoment(min(Date(), date), next)
                }
            )) {
                if moment.precision == .stage { Text("仅阶段").tag(JournalMoment.Precision.stage) }
                ForEach([JournalMoment.Precision.day, .estimate, .exact], id: \.self) { Text($0.rawValue).tag($0) }
            }
        }
        DatePicker(label, selection: Binding(
            get: { moment.calendarDate },
            set: { moment = JournalMoment($0, moment.precision) }
        ), in: ...Date(), displayedComponents: moment.instant == nil ? [.date] : [.date, .hourAndMinute])
    }
}

struct BackgroundFields: View {
    @Binding var background: ActivityBackground
    let items: [JournalItem]

    var body: some View {
        DisclosureGroup("背景与物品") {
            ChoiceField(title: "润滑", choice: $background.lubricant, options: ["有", "无"])
            TextField("外部内容", text: $background.external)
            TextField("姿势", text: $background.posture)
            TextField("环境", text: $background.environment)
            ForEach(items.filter { !$0.isTag }) { item in
                if !item.archived || background.items.contains(item.id) {
                    Toggle(item.name, isOn: Binding(
                        get: { background.items.contains(item.id) },
                        set: { selected in
                            background.items.removeAll { $0 == item.id }
                            if selected { background.items.append(item.id) }
                        }
                    ))
                }
            }
        }
        DisclosureGroup("标签") {
            ForEach(items.filter(\.isTag)) { item in
                if !item.archived || background.tagIDs?.contains(item.id) == true {
                    Toggle(item.name, isOn: Binding(
                        get: { background.tagIDs?.contains(item.id) == true },
                        set: { selected in
                            var selectedIDs = background.tagIDs ?? []
                            selectedIDs.removeAll { $0 == item.id }
                            if selected { selectedIDs.append(item.id) }
                            background.tagIDs = selectedIDs
                        }
                    ))
                }
            }
            TextField("临时标签，用逗号分隔", text: $background.tags)
            Text("常用标签在私人活动记录的「物品与标签管理」中维护。").font(.footnote)
        }
        TextField("备注或心得", text: $background.note, axis: .vertical)
    }
}

struct ChoiceField: View {
    let title: String
    @Binding var choice: String
    let options: [String]

    var body: some View {
        Picker(title, selection: $choice) {
            Text("未填写").tag("")
            ForEach(options, id: \.self) { Text($0).tag($0) }
        }
    }
}

struct ActivityFields: View {
    @Binding var activity: PrivateActivity
    let items: [JournalItem]

    var body: some View {
        Section("活动") {
            Picker("类型", selection: $activity.kind) {
                ForEach(ActivityKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            MomentFields(label: activity.live ? "开始" : "活动日期", moment: Binding(
                get: { activity.start }, set: { activity.changeStart(to: $0) }
            ), fixedPrecision: activity.live)
            if let end = activity.end {
                DatePicker("结束", selection: Binding(get: { activity.end ?? end }, set: { activity.updateFinish($0) }), in: ...Date())
                LabeledContent("有效时长", value: TrainingScreen.duration(activity.elapsed(at: end) ?? 0))
            }
        }
        Section("个人事件") {
            Picker("发生情况", selection: Binding(get: { activity.answer }, set: { activity.setAnswer($0) })) {
                ForEach(EventAnswer.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if activity.answer == .occurred {
                Text("本次共 \(activity.events.count) 次").font(.headline)
                ForEach($activity.events) { $event in
                    DisclosureGroup(event.moment.label) {
                        MomentFields(label: "事件时间", moment: $event.moment)
                        Button("移除此事件", role: .destructive) {
                            let id = event.id
                            activity.events.removeAll { $0.id == id }
                            if activity.events.isEmpty { activity.answer = .unknown }
                        }
                    }
                }
                Button("再添加一次事件") {
                    activity.appendEvent(at: activity.events.last?.moment ?? activity.start)
                }.accessibilityIdentifier("add-private-event")
            }
        }
        Section { BackgroundFields(background: $activity.background, items: items) }
    }
}

struct ItemManager: View {
    let items: [JournalItem]
    let commit: JournalCommit
    @State private var draft = JournalItem(name: "")
    @State private var erase: JournalItem?
    @State private var tags = false

    private var name: String { draft.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var duplicate: Bool {
        tags && items.contains { $0.isTag && $0.id != draft.id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    var body: some View {
        Form {
            Picker("管理内容", selection: $tags) {
                Text("物品").tag(false)
                Text("标签").tag(true)
            }
            .pickerStyle(.segmented)
            .onChange(of: tags) { _, _ in draft = JournalItem(name: "") }
            Text(tags ? "标签描述这次活动，例如「疲劳」。同一个标签可以用于多次活动。" : "物品记录本次用过的实体，例如「器具 A」。可同时选多个物品。")
                .font(.footnote)
            Section(items.contains(where: { $0.id == draft.id }) ? "修改" : "新建") {
                TextField("名称或代号", text: $draft.name)
                if !tags {
                    TextField("类别", text: $draft.category)
                    TextField("备注", text: $draft.note)
                }
                if duplicate { Text("已有同名标签，请检查已归档的标签。") }
                Button(tags ? "保存标签" : "保存物品") {
                    var value = draft
                    value.name = name
                    value.tag = tags
                    commit(.item(value), .items)
                    draft = JournalItem(name: "")
                }.disabled(name.isEmpty || duplicate)
                if items.contains(where: { $0.id == draft.id }) {
                    Button("取消修改") { draft = JournalItem(name: "") }
                }
            }
            ForEach(items.filter { $0.isTag == tags }) { item in
                Section(item.name) {
                    Text("创建于 " + item.created.formatted(date: .numeric, time: .omitted)).font(.caption)
                    if !item.category.isEmpty { Text(item.category) }
                    if !item.note.isEmpty { Text(item.note) }
                    Button("在顶部修改") { draft = item }
                    Button(item.archived ? "取消归档" : "归档") {
                        if draft.id == item.id { draft = JournalItem(name: "") }
                        var updated = item
                        updated.archived.toggle()
                        commit(.item(updated), .items)
                    }
                    Button("彻底清除", role: .destructive) { erase = item }
                }
            }
        }
        .navigationTitle("物品与标签管理")
        .alert(tags ? "清除标签与历史关联？" : "清除物品与历史关联？", isPresented: Binding(
            get: { erase != nil }, set: { if !$0 { erase = nil } }
        ), presenting: erase) { item in
            Button("清除", role: .destructive) {
                if draft.id == item.id { draft = JournalItem(name: "") }
                commit(.erase(item.id), .items)
            }
            Button("取消", role: .cancel) {}
        } message: { item in
            Text("将移除「\(item.name)」及其历史关联。已导出的外部副本仍会保留。")
        }
    }
}

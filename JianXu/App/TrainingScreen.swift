import SwiftUI

@MainActor struct TrainingScreen: View {
    @ObservedObject var coach: TrainingController
    @ObservedObject var voice: TrainingVoice
    let configuration: String
    let preferences: TrainingPreferences
    let history: [TrainingTimeline]
    let demo: Bool
    let library: LibrarySnapshot
    let saveThenRecord: (ActivityBackground) -> Void
    let discardKeepingEvent: () -> Void
    let notice: String
    let saving: Bool
    let checkpoint: () -> Void
    let close: () -> Void
    let conclude: (Bool) -> Void
    @State private var showDiscard = false
    @State private var condition: PracticeCondition = .unknown
    @State private var health = HealthContext()
    @State private var previousSeconds: TimeInterval = 0
    @State private var reminder = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let current = coach.timeline {
                        if current.phase == .finished {
                            review(current)
                        } else {
                            active(current)
                        }
                    } else {
                        prepare
                    }
                    if !notice.isEmpty { Text(notice).foregroundStyle(.yellow) }
                    if !voice.status.isEmpty { Text(voice.status).font(.footnote).foregroundStyle(.secondary) }
                }
                .padding(24)
                .frame(maxWidth: 540, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Color(red: 0.06, green: 0.11, blue: 0.10).ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                if let current = coach.timeline, current.phase == .practice || current.phase == .adjustment {
                    controls(current)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(.regularMaterial)
                }
            }
            .navigationTitle(demo ? "个人训练 · 演示数据" : "个人训练")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if coach.timeline == nil {
                    ToolbarItem(placement: .topBarLeading) { Button("返回", action: close) }
                } else if coach.timeline?.phase == .practice || coach.timeline?.phase == .adjustment {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            voice.stop()
                            if coach.interrupt() { checkpoint() }
                        } label: {
                            Label("暂停", systemImage: "pause.circle").labelStyle(.titleAndIcon)
                        }
                        .accessibilityIdentifier("pause-training")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        voice.enabled.toggle()
                        if !voice.enabled { voice.stop() }
                    } label: {
                        Label(voice.enabled ? "静音" : "开启语音", systemImage: voice.enabled ? "speaker.wave.2" : "speaker.slash")
                    }
                    .labelStyle(.iconOnly)
                }
            }
        }
        .preferredColorScheme(.dark)
        .tint(Color(red: 0.56, green: 0.86, blue: 0.78))
        .confirmationDialog("丢弃本次训练？", isPresented: $showDiscard, titleVisibility: .visible) {
            if coach.timeline?.resolvedReview.event != nil {
                Button("只保留事件时间") { voice.stop(); discardKeepingEvent() }
            }
            Button("丢弃", role: .destructive) { voice.stop(); conclude(false) }
        }
        .task {
            previousSeconds = coach.visibleTimeline()?.phaseSeconds ?? 0
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                coach.refresh()
                checkReminder()
            }
        }
    }

    private func checkReminder() {
        guard let current = coach.visibleTimeline(), current.phase == .practice else { return }
        let cue = current.dueCue(after: previousSeconds, fallbackInterval: preferences.reminderSeconds)
        previousSeconds = current.phaseSeconds
        let available = voice.enabled && preferences.confirmationsOnly != true && preferences.reminderSeconds > 0
        switch cue {
        case .ordinary:
            guard available else { return }
            let lines = ["身体有没有不自觉地用力？", "现在的呼吸还自然吗？",
                         "你感觉自己还有调节的余地吗？", "和刚才相比，身体有什么变化？"]
            voice.speak(lines[reminder % lines.count], ifIdle: true)
            reminder += 1
        case .focus:
            coach.consumeFocus(available: available)
            checkpoint()
            guard coach.timeline?.rounds.last?.focus == .requested else { return }
            let lines = ["现在还能从容地停下来吗？", "留意一下，现在还有多少调节的余地？",
                         "感受一下，现在是否需要停下来观察一下？",
                         "和刚开始相比，现在还能轻松地掌握节奏吗？"]
            let round = current.rounds.count
            let id = current.id
            voice.speakFocus(lines[(round - 1) % lines.count]) { started in
                coach.resolveFocus(sessionID: id, round: round, started: started)
                checkpoint()
            }
        case nil:
            break
        }
    }

    private var prepare: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("准备").font(.largeTitle.bold())
            Text(configuration).foregroundStyle(.secondary)
            Text(library.interval(before: Date())).font(.footnote).foregroundStyle(.secondary)
            Text("准备时间不计入训练。练习节奏由你决定，可以随时停下。")
            ReminderPreparation(condition: $condition, history: history, preferences: preferences,
                                enabled: voice.enabled, demo: demo)
            Toggle("本次开启语音", isOn: $voice.enabled)
                .onChange(of: voice.enabled) { _, value in if !value { voice.stop() } }
            Toggle("本次允许手机扬声器", isOn: $voice.speakerAllowed)
            if voice.enabled {
                Button("试听准备引导") {
                    voice.speak("找一个舒适的位置。放松肩膀，保持自然呼吸。留意身体的变化，准备好后再开始。")
                }
            }
            primary("开始第一轮") {
                coach.start(configuration: configuration, condition: condition,
                            history: history, preferences: preferences, health: health.values.isEmpty ? nil : health)
                announceAndCheckpoint("开始。")
            }
            HealthFields(snapshot: $health, demo: demo)
            DisclosureGroup("两种结束方式有什么区别？") {
                Text("发生射精且想记录时，点「标记并结束」。只想结束训练，点「结束训练」，事件状态留空。两种方式都会进入复盘。")
                    .padding(.top, 8)
            }
            Text("「停下来」进入调节，计时继续。左上角暂停会冻结计时，也可以从那里丢弃本次训练。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func active(_ current: TrainingTimeline) -> some View {
        Text("第 " + String(current.rounds.count) + " 轮").foregroundStyle(.secondary)
        Text(current.phase == .practice ? "练习中" : current.phase == .adjustment ? "调节与观察" : "暂时中断")
            .font(.largeTitle.bold())
        if preferences.alwaysShowTime || coach.showTime {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let live = coach.visibleTimeline() ?? current
                HStack(spacing: 16) {
                    clock("有效总时长", live.effectiveSeconds)
                    Divider()
                    clock(live.displayedPhase == .adjustment ? "本轮调节" : "本轮练习", live.phaseSeconds)
                }
            }
        } else {
            Button { coach.revealTime() } label: {
                Label("查看时间", systemImage: "timer").frame(minHeight: 44)
            }
        }
        if coach.undoUntil != nil {
            Button {
                if coach.undo() { announceAndCheckpoint("已撤销。") }
            } label: {
                Label("撤销", systemImage: "arrow.uturn.backward").frame(minHeight: 44)
            }
            .buttonStyle(.bordered)
        }
        if current.phase == .adjustment {
            Text("等自己准备好后再继续。")
            Text("刚才停下时的感受").foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 144), spacing: 12)], spacing: 12) {
                ForEach(TrainingTimeline.Feeling.allCases, id: \.self) { feeling in
                    Button {
                        coach.describeStop(feeling)
                        checkpoint()
                    } label: {
                        Label(feeling.rawValue, systemImage: current.rounds.last?.feeling == feeling
                              ? "checkmark.circle.fill" : "circle")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        if current.phase == .interrupted {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if current.canResume(at: context.date) {
                    primary(current.priorPhase == .adjustment ? "继续调节" : "继续练习") {
                        if coach.resume() { announceAndCheckpoint("继续。") }
                    }
                    if current.priorPhase == .adjustment {
                        Button("开始下一轮") {
                            if coach.resume(nextRound: true) { announceAndCheckpoint("继续。") }
                        }
                    }
                } else {
                    Text("已达到恢复时限，可以收尾或丢弃。")
                }
            }
            .disabled(saving)
            endingButtons.disabled(saving)
            if current.condition?.comparable == true && current.changedFromRound == nil {
                Button("标记条件已变化（本轮起停用历史参考）") {
                    coach.markConditionChange()
                    checkpoint()
                }.disabled(saving)
            }
            Divider()
            Button("丢弃本次训练", role: .destructive) { showDiscard = true }
                .frame(minHeight: 44)
                .disabled(saving)
        }
    }

    private func clock(_ label: String, _ seconds: TimeInterval) -> some View {
        VStack(spacing: 6) {
            Text(label).font(.subheadline).foregroundStyle(.secondary)
            Text(Self.duration(seconds))
                .font(.largeTitle.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.5)
        }
        .frame(maxWidth: .infinity)
    }

    private func controls(_ current: TrainingTimeline) -> some View {
        VStack(spacing: 14) {
            primary(current.phase == .practice ? "停下来" : "继续") {
                if coach.toggle() {
                    let stop = preferences.confirmationsOnly == true ? "已停下。" : "已停下。放松肩膀，留意呼吸。"
                    let phrase = coach.timeline?.phase == .adjustment ? stop : "继续。"
                    announceAndCheckpoint(phrase)
                }
            }
            endingButtons
        }
    }

    private var endingButtons: some View {
        HStack(spacing: 12) {
            Button { end(.marked) } label: {
                VStack(spacing: 5) {
                    Label("标记并结束", systemImage: "flag.fill")
                    Text("记录本次事件").font(.caption)
                }.frame(maxWidth: .infinity, minHeight: 54)
            }.tint(.orange)
            Button { end(.ordinary) } label: {
                VStack(spacing: 5) {
                    Label("结束训练", systemImage: "stop.circle")
                    Text("事件留空").font(.caption)
                }.frame(maxWidth: .infinity, minHeight: 54)
            }.tint(.white)
            .accessibilityIdentifier("end-training")
        }
        .buttonStyle(.bordered)
    }

    private func roundSummary(_ rounds: [TrainingTimeline.Round]) -> some View {
        ViewThatFits(in: .horizontal) {
            Grid(alignment: .trailing, horizontalSpacing: 24, verticalSpacing: 10) {
                GridRow {
                    Text("轮次")
                    Text("练习")
                    Text("调节")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                ForEach(rounds.indices, id: \.self) { index in
                    GridRow {
                        Text("第 \(index + 1) 轮")
                        Text(Self.duration(rounds[index].practice))
                        Text(rounds[index].adjustment.map { Self.duration($0) } ?? "—")
                    }
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(rounds.indices, id: \.self) { index in
                    Text("第 \(index + 1) 轮").font(.headline)
                    LabeledContent("练习", value: Self.duration(rounds[index].practice))
                    LabeledContent("调节", value: rounds[index].adjustment.map { Self.duration($0) } ?? "—")
                }
            }
        }
        .monospacedDigit()
    }

    private func reviewSummary(_ current: TrainingTimeline) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("本次复盘").font(.largeTitle.bold())
            Text("第一轮有效练习时长").foregroundStyle(.secondary)
            Text(Self.duration(current.rounds.first?.practice ?? 0)).font(.title.monospacedDigit())
            Text("共 \(current.rounds.count) 轮 · 恢复 \(current.recoveryCount) 次")
            Text((current.approximateEnd || current.estimatedPractice > 0 ? "有效总时长约 " : "有效总时长 ") + Self.duration(current.reviewSeconds))
            if current.estimatedPractice > 0 { Text("含中断期间补记练习约 \(current.estimatedPractice) 秒") }
            Text("结束于第 \(current.rounds.count) 轮 · \(current.lastStage) · " + current.resolvedReview.answer.rawValue)
            if let event = current.resolvedReview.event { Text(event.moment.label).font(.footnote) }
            DisclosureGroup("上次可比训练") {
                if let prior = TrainingAnalytics.previousMatch(for: current, in: history),
                   let first = current.rounds.first, let previous = prior.rounds.first {
                    Text(prior.started.formatted(date: .abbreviated, time: .omitted))
                    Text("本次 \(Self.duration(first.practice)) · \(first.feeling?.rawValue ?? "未填")")
                    Text("上次 \(Self.duration(previous.practice)) · \(previous.feeling?.rawValue ?? "未填")")
                    Text("相差 \((first.practice - previous.practice).formatted(.number.precision(.fractionLength(0...1)))) 秒")
                } else {
                    Text("暂无同润滑条件、同首轮结束方式且计时连续可信的更早记录。")
                }
            }
            DisclosureGroup("时长明细") {
                let practice = current.rounds.map(\.practice)
                let adjustment = current.rounds.compactMap(\.adjustment)
                LabeledContent("累计练习", value: Self.duration(practice.reduce(0, +)))
                LabeledContent("累计调节", value: Self.duration(adjustment.reduce(0, +)))
                let resumed = current.rounds.dropLast().filter { !$0.interrupted }.compactMap(\.adjustment).sorted()
                if !resumed.isEmpty {
                    let typical = (resumed[(resumed.count - 1) / 2] + resumed[resumed.count / 2]) / 2
                    LabeledContent("恢复时长中位数", value: Self.duration(typical))
                }
                LabeledContent("中断", value: Self.duration(current.totalInterruption))
                LabeledContent("最长练习", value: Self.duration(practice.max() ?? 0))
                LabeledContent("最短练习", value: Self.duration(practice.min() ?? 0))
            }
            roundSummary(current.rounds)
            ReminderReport(training: current)
        }
    }

    private func review(_ current: TrainingTimeline) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            primary(saving ? "正在保存…" : "保存并退出") { voice.stop(); conclude(true) }
                .disabled(saving)
            if coach.undoUntil != nil {
                Button("撤销结束") {
                    if coach.undo() { announceAndCheckpoint("已撤销。") }
                }.disabled(saving)
            }
            DisclosureGroup("补充感受或修正事件时间") {
                TrainingQuestions(training: Binding(get: { coach.timeline ?? current }, set: { value in
                coach.updateFinished(value)
                checkpoint()
                }), items: library.items ?? [])
            }
            .disabled(saving)
            reviewSummary(current)
            Button("保存并补记后续活动") {
                voice.stop()
                saveThenRecord(current.resolvedReview.background)
            }.disabled(saving)
            Button("丢弃本次", role: .destructive) { showDiscard = true }
                .disabled(saving)
        }
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.title2.bold()).frame(maxWidth: .infinity, minHeight: 76)
        }
        .buttonStyle(.borderedProminent)
    }

    private func end(_ reason: TrainingTimeline.Ending) {
        if coach.finish(reason) { announceAndCheckpoint("已结束。") }
    }

    private func announceAndCheckpoint(_ text: String) {
        previousSeconds = coach.visibleTimeline()?.phaseSeconds ?? 0
        voice.speak(text)
        checkpoint()
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let value = Int(max(0, seconds))
        return String(format: "%02d:%02d", value / 60, value % 60)
    }
}

import SwiftUI

@MainActor struct TrainingScreen: View {
    @ObservedObject var coach: TrainingController
    @ObservedObject var voice: TrainingVoice
    let configuration: String
    let preferences: TrainingPreferences
    let notice: String
    let saving: Bool
    let checkpoint: () -> Void
    let close: () -> Void
    let conclude: (Bool) -> Void
    @State private var showDiscard = false
    @State private var lastReminderSlot = 0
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
            .navigationTitle("个人训练")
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
            Button("丢弃", role: .destructive) { voice.stop(); conclude(false) }
        }
        .task {
            lastReminderSlot = reminderSlot
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                coach.refresh()
                let slot = reminderSlot
                if slot > lastReminderSlot {
                    lastReminderSlot = slot
                    let lines = ["留意一下现在的身体感受。", "和刚才相比，感觉有什么变化？",
                                 "你感觉自己还有调节的余地吗？"]
                    voice.speak(lines[reminder % lines.count], ifIdle: true)
                    reminder += 1
                }
            }
        }
    }

    private var reminderSlot: Int {
        guard preferences.reminderSeconds > 0, let current = coach.visibleTimeline(),
              current.phase == .practice else { return 0 }
        return Int(current.phaseSeconds) / preferences.reminderSeconds
    }

    private var prepare: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("准备").font(.largeTitle.bold())
            Text(configuration).foregroundStyle(.secondary)
            Text("准备时间不计入训练。练习节奏由你决定，可以随时停下。")
            Toggle("本次开启语音", isOn: $voice.enabled)
                .onChange(of: voice.enabled) { _, value in if !value { voice.stop() } }
            Toggle("本次允许手机扬声器", isOn: $voice.speakerAllowed)
            if voice.enabled {
                Button("试听准备引导") {
                    voice.speak("找一个舒适的位置。放松肩膀，保持自然呼吸。留意身体的变化，准备好后再开始。")
                }
            }
            primary("开始第一轮") {
                coach.start(configuration: configuration)
                announceAndCheckpoint("开始。")
            }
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
                    let phrase = coach.timeline?.phase == .adjustment
                        ? "已停下。放松肩膀，留意呼吸。" : "继续。"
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

    private func roundSummary(_ round: TrainingTimeline.Round, number: Int) -> String {
        let practice = Self.duration(round.practice)
        let adjustment = round.adjustment.map { Self.duration($0) } ?? "—"
        return "第 \(number) 轮 · 练习 \(practice) · 调节 \(adjustment)"
    }

    private func reviewSummary(_ current: TrainingTimeline) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("本次复盘").font(.largeTitle.bold())
            Text("第一轮有效练习时长").foregroundStyle(.secondary)
            Text(Self.duration(current.rounds.first?.practice ?? 0)).font(.title.monospacedDigit())
            Text("共 \(current.rounds.count) 轮 · 恢复 \(current.recoveryCount) 次")
            Text("有效总时长 " + Self.duration(current.effectiveSeconds))
            if let ending = current.ending { Text(ending.rawValue).foregroundStyle(.secondary) }
            ForEach(current.rounds.indices, id: \.self) { index in
                Text(roundSummary(current.rounds[index], number: index + 1))
            }
        }
    }

    private func review(_ current: TrainingTimeline) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            reviewSummary(current)
            primary(saving ? "正在保存…" : "保存并退出") { voice.stop(); conclude(true) }
                .disabled(saving)
            if coach.undoUntil != nil {
                Button("撤销结束") {
                    if coach.undo() { announceAndCheckpoint("已撤销。") }
                }.disabled(saving)
            }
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
        lastReminderSlot = reminderSlot
        voice.speak(text)
        checkpoint()
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let value = Int(max(0, seconds))
        return String(format: "%02d:%02d", value / 60, value % 60)
    }
}

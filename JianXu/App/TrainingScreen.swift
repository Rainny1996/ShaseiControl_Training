import SwiftUI

@MainActor struct TrainingScreen: View {
    @ObservedObject var coach: TrainingController
    @ObservedObject var voice: TrainingVoice
    let configuration: String
    let notice: String
    let saving: Bool
    let checkpoint: () -> Void
    let close: () -> Void
    let conclude: (Bool) -> Void
    @State private var showDiscard = false
    @State private var nextReminder: TimeInterval = .infinity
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
            .navigationTitle("个人训练")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if coach.timeline == nil {
                    ToolbarItem(placement: .topBarLeading) { Button("返回", action: close) }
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
            if coach.timeline?.phase == .practice { nextReminder = coach.uptime + 60 }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                coach.refresh()
                if coach.timeline?.phase == .practice, coach.uptime >= nextReminder {
                    let lines = ["留意一下现在的身体感受。", "和刚才相比，感觉有什么变化？",
                                 "你感觉自己还有调节的余地吗？"]
                    voice.speak(lines[reminder % lines.count], ifIdle: true)
                    reminder += 1
                    nextReminder = coach.uptime + 60
                }
            }
        }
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
        }
    }

    @ViewBuilder private func active(_ current: TrainingTimeline) -> some View {
        Text("第 " + String(current.rounds.count) + " 轮").foregroundStyle(.secondary)
        Text(current.phase == .practice ? "练习中" : current.phase == .adjustment ? "调节与观察" : "暂时中断")
            .font(.largeTitle.bold())
        if current.phase == .adjustment {
            Text("等自己准备好后再继续。")
            Text("刚才停下时的感受").foregroundStyle(.secondary)
            ForEach(TrainingTimeline.Feeling.allCases, id: \.self) { feeling in
                Button {
                    coach.describeStop(feeling)
                    checkpoint()
                } label: {
                    Label(feeling.rawValue, systemImage: current.rounds.last?.feeling == feeling
                          ? "checkmark.circle.fill" : "circle")
                }
            }
        }
        if coach.showTime {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                Text(Self.duration(coach.visibleTimeline()?.effectiveSeconds ?? 0))
                    .font(.title.monospacedDigit())
            }
        } else {
            Button("查看时间") { coach.revealTime() }
        }
        if current.phase == .interrupted {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                if current.canResume(at: context.date) {
                    primary("恢复原阶段") {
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
        } else {
            primary(current.phase == .practice ? "停下来" : "继续") {
                if coach.toggle() {
                    let phrase = coach.timeline?.phase == .adjustment
                        ? "已停下。放松肩膀，留意呼吸。" : "继续。"
                    announceAndCheckpoint(phrase)
                }
            }
            Button("临时中断") {
                voice.stop()
                if coach.interrupt() { checkpoint() }
            }
        }
        if coach.undoUntil != nil {
            Button("撤销") {
                if coach.undo() { announceAndCheckpoint("已撤销。") }
            }
        }
        HStack(spacing: 20) {
            Button("标记并结束") { end(.marked) }
            Button("结束训练") { end(.ordinary) }
        }
        Button("丢弃本次", role: .destructive) { showDiscard = true }
            .disabled(saving)
    }

    private func review(_ current: TrainingTimeline) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("本次复盘").font(.largeTitle.bold())
            Text("第一轮有效练习时长").foregroundStyle(.secondary)
            Text(Self.duration(current.rounds.first?.practice ?? 0)).font(.title.monospacedDigit())
            Text("共 " + String(current.rounds.count) + " 轮 · 恢复 " + String(current.recoveryCount) + " 次")
            Text("有效总时长 " + Self.duration(current.effectiveSeconds))
            if let ending = current.ending { Text(ending.rawValue).foregroundStyle(.secondary) }
            ForEach(current.rounds.indices, id: \.self) { index in
                let item = current.rounds[index]
                Text("第 " + String(index + 1) + " 轮 · 练习 " + Self.duration(item.practice)
                     + " · 调节 " + (item.adjustment.map(Self.duration) ?? "—"))
            }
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
        nextReminder = coach.timeline?.phase == .practice ? coach.uptime + 60 : .infinity
        voice.speak(text)
        checkpoint()
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let value = Int(max(0, seconds))
        return String(format: "%02d:%02d", value / 60, value % 60)
    }
}

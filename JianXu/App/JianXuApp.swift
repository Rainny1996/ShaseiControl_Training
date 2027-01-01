import SwiftUI
import AVFoundation

@main struct JianXuApp: App {
    var body: some Scene { WindowGroup { AppRoot() } }
}

@MainActor struct AppRoot: View {
    private enum Tab: Hashable { case home, history, analysis, settings }
    private enum CredentialAction: Equatable { case initialize, recover }

    @Environment(\.scenePhase) private var phase
    @AppStorage("jianxu.auth.failures") private var failures = 0
    @AppStorage("jianxu.auth.retryAfter") private var retryAfter = 0.0

    @State private var library = LocalLibrary()
    @AppStorage("automaticBackupBookmark") private var automaticBackupBookmark = Data()
    @State private var automaticBackupPassword = ""
    @State private var automaticBackupStatus = ""
    @State private var automaticBackupTask: Task<Void, Never>?
    @State private var exists: Bool?
    @State private var session: LocalLibrary.Session?
    @State private var demo: LibrarySnapshot?
    @State private var revision = 0
    @State private var busy = false
    @State private var password = ""
    @State private var confirmation = ""
    @State private var code = ""
    @State private var proposedCode: String?
    @State private var codeRecorded = false
    @State private var credentialAction: CredentialAction = .initialize
    @State private var recovering = false
    @State private var message = ""
    @State private var configuration = ""
    @State private var preferences = TrainingPreferences()
    @State private var showPreferences = false
    @FocusState private var configurationFocused: Bool
    @State private var tab: Tab = .home
    @StateObject private var coach = TrainingController()
    @StateObject private var voice = TrainingVoice()
    @State private var trainingOpen = false
    @State private var journal: JournalDestination?
    @State private var journalError = ""
    @State private var pendingActivityID: UUID?
    @State private var returnToPrivateTimer: UUID?
    @State private var followUp: ActivityBackground?
    @State private var trainingSaving = false
    @State private var trainingNotice = ""
    @State private var trainingWrite: Task<Void, Never>?
    @State private var lastCheckpoint: TimeInterval = 0
    @State private var lastInteraction = ContinuousClock().now

    private var snapshot: LibrarySnapshot? { demo ?? session?.snapshot }
    private var unlocked: Bool { session != nil }
    private let tint = Color(red: 0.13, green: 0.40, blue: 0.34)

    var body: some View {
        Group {
            if phase != .active {
                VStack(spacing: 14) {
                    mark
                    Text("间序").font(.title.bold())
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.background)
                .accessibilityLabel("间序已遮挡")
            } else if unlocked, let journal, let snapshot {
                journalScreen(journal, library: snapshot)
                    .background(InteractionObserver { lastInteraction = ContinuousClock().now })
            } else if unlocked && trainingOpen {
                TrainingScreen(coach: coach, voice: voice, configuration: snapshot?.configurationName ?? "默认配置",
                               preferences: snapshot?.trainingPreferences ?? TrainingPreferences(),
                               history: snapshot?.entries.compactMap(\.training) ?? [],
                               demo: demo != nil,
                               library: snapshot ?? LibrarySnapshot(),
                               saveThenRecord: { info in
                                   followUp = info
                                   concludeTraining(true)
                               },
                               discardKeepingEvent: { concludeTraining(false, keepEvent: true) },
                               notice: trainingNotice, saving: trainingSaving,
                               checkpoint: checkpointTraining, close: closeTraining, conclude: { concludeTraining($0) })
                    .background(InteractionObserver { lastInteraction = ContinuousClock().now })
            } else if unlocked {
                libraryTabs
                    .background(InteractionObserver {
                        lastInteraction = ContinuousClock().now
                    })
                    .onChange(of: tab) { _, _ in lastInteraction = ContinuousClock().now }
            } else {
                lockScreen
            }
        }
        .tint(tint)
        .task {
            exists = await library.exists()
            voice.onInterruption = {
                if coach.interrupt() { checkpointTraining() }
            }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                let activeTraining = coach.timeline.map { $0.phase == .practice || $0.phase == .adjustment } ?? false
                if unlocked, activeTraining, phase == .active, coach.uptime - lastCheckpoint >= 5 {
                    checkpointTraining()
                }
                let timingPrivate: Bool
                if case .live(let activity, false) = journal { timingPrivate = activity.running && !activity.paused }
                else { timingPrivate = false }
                if unlocked, !activeTraining, !timingPrivate,
                   lastInteraction.duration(to: ContinuousClock().now) >= .seconds(60) { lock() }
            }
        }
        .onChange(of: session?.snapshot) { old, new in
            guard var new else { return }
            var previous = old
            previous?.trainingDraft = nil
            previous?.privateDraft = nil
            new.trainingDraft = nil
            new.privateDraft = nil
            if previous != new { queueAutomaticBackup() }
        }
        .onChange(of: phase) { _, next in
            if next != .active { voice.stop() }
            if next == .background { lock() }
            if next == .active, !unlocked {
                Task { exists = await library.exists() }
            }
        }
    }

    private var mark: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 19).fill(tint)
            Circle().trim(from: 0.06, to: 0.43)
                .stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-18)).padding(15)
            Circle().trim(from: 0.54, to: 0.91)
                .stroke(.white.opacity(0.6), style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-18)).padding(15)
        }
        .frame(width: 62, height: 62)
        .accessibilityHidden(true)
    }

    private var weeklyPlanEditor: some View {
        let sessions = Binding<Int>(get: { preferences.weeklyPlan?.sessions ?? 3 }, set: { value in
            var plan = preferences.weeklyPlan ?? WeeklyPlan(); plan.sessions = value; preferences.weeklyPlan = plan
        })
        let minutes = Binding<Int>(get: { preferences.weeklyPlan?.minutes ?? 15 }, set: { value in
            var plan = preferences.weeklyPlan ?? WeeklyPlan(); plan.minutes = value; preferences.weeklyPlan = plan
        })
        return VStack(alignment: .leading) {
            Toggle("启用每周计划", isOn: Binding(get: { preferences.weeklyPlan != nil }, set: {
                preferences.weeklyPlan = $0 ? (preferences.weeklyPlan ?? WeeklyPlan()) : nil
            }))
            if preferences.weeklyPlan != nil {
                Stepper("每周目标：\(sessions.wrappedValue) 场", value: sessions, in: 1...7)
                Stepper("每场建议：\(minutes.wrappedValue) 分钟", value: minutes, in: 5...60, step: 5)
                Text("计划只作为离线提醒和自我复盘参考，不会自动记录或推断完成情况。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var lockScreen: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                mark
                Text("间序").font(.largeTitle.bold())
                if exists == nil {
                    ProgressView()
                } else if let proposedCode {
                    Text("请另存这份恢复码").font(.title2.bold())
                    Text("恢复码可以为这台设备上的资料库重设密码。")
                    Text(proposedCode).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    Toggle("我已妥善保存", isOn: $codeRecorded)
                        .accessibilityIdentifier("recovery-code-recorded")
                    Button("确认并打开资料库") { commitCredential(proposedCode) }
                        .buttonStyle(.borderedProminent).disabled(!codeRecorded || busy)
                    Button("返回") { clearCredentialProposal() }.disabled(busy)
                } else {
                    Text(exists == false ? "建立本机资料库" : recovering ? "重设应用密码" : "应用已锁定")
                        .font(.title2.bold())
                    if recovering {
                        SecureField("独立恢复码", text: $code)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                    }
                    SecureField(recovering ? "新密码" : "应用密码", text: $password)
                        .accessibilityIdentifier("application-password")
                        .textContentType(exists == false || recovering ? .newPassword : .password)
                        .submitLabel(.go)
                        .onSubmit { primaryCredentialAction() }
                    if exists == false || recovering {
                        SecureField("再次输入密码", text: $confirmation)
                            .accessibilityIdentifier("confirm-password")
                            .textContentType(.newPassword)
                        Text("至少 6 个字符").font(.footnote).foregroundStyle(.secondary)
                    }
                    Button(exists == false || recovering ? "下一步" : "解锁") { primaryCredentialAction() }
                        .buttonStyle(.borderedProminent).disabled(busy || password.isEmpty)
                    if exists == true {
                        Button(recovering ? "返回解锁" : "忘记密码") {
                            resetInputs()
                            recovering.toggle()
                        }.disabled(busy)
                    }
                }
                if busy { ProgressView() }
                if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
            }
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 420, alignment: .leading)
            .padding(28)
            .padding(.top, 56)
        }
        .frame(maxWidth: .infinity)
    }

    private var libraryTabs: some View {
        VStack(spacing: 0) {
            if demo != nil {
                HStack {
                    Label("演示资料", systemImage: "flask")
                    Spacer()
                    Button("退出演示") { switchDemo(false) }
                }
                .padding(12)
                .background(tint.opacity(0.1))
            }
            Group {
              switch tab {
              case .home:
                NavigationStack {
                    List {
                        Section {
                            Text(snapshot?.configurationName ?? "默认配置").font(.headline)
                            Text("本机资料库").foregroundStyle(.secondary)
                                .accessibilityIdentifier("library-home-ready")
                        } header: {
                            Text("当前配置")
                        }
                        Section {
                            if let draft = snapshot?.privateDraft {
                                Button("查看私人活动草稿") {
                                    if draft.running { journal = .live(draft, confirm: true) }
                                    else { journal = .edit(.init(activity: draft), existing: false) }
                                }
                            } else {
                                Button(coach.timeline == nil && snapshot?.trainingDraft == nil ? "开始停动训练" : "查看上次草稿") {
                                    openTraining()
                                }
                            }
                            Button("私人活动记录") { journal = .create(nil) }
                                .accessibilityIdentifier("open-private")
                        }.disabled(busy)
                        if !journalError.isEmpty {
                            Text(journalError).foregroundStyle(.red)
                        }
                        if demo == nil {
                            Section {
                                Button("查看演示") { switchDemo(true) }.disabled(busy)
                            }
                        }
                        Section {
                            Button("打开设置") { tab = .settings }
                        }
                    }.navigationTitle("间序")
                    .toolbar { lockButton }
                }
              case .history:
                NavigationStack {
                    JournalHistory(library: snapshot ?? LibrarySnapshot(), navigate: { journal = $0 },
                                   commit: commitJournal)
                        .disabled(busy)
                        .toolbar { lockButton }
                        .safeAreaInset(edge: .bottom) {
                            if !journalError.isEmpty { Text(journalError).foregroundStyle(.red) }
                        }
                }
              case .analysis:
                NavigationStack {
                    AnalyticsView(entries: snapshot?.entries ?? [])
                        .toolbar { lockButton }
                }
              case .settings:
                NavigationStack {
                    Form {
                        Section("训练配置") {
                            TextField("配置名称", text: $configuration)
                                .accessibilityIdentifier("configuration-name")
                                .focused($configurationFocused)
                                .submitLabel(.done)
                                .onSubmit { saveConfiguration() }
                                .onChange(of: configuration) { _, _ in lastInteraction = ContinuousClock().now }
                            Button {
                                configurationFocused = false
                                showPreferences.toggle()
                            } label: {
                                HStack {
                                    Text("计时与语音")
                                    Spacer()
                                    Image(systemName: showPreferences ? "chevron.up" : "chevron.down")
                                }
                            }
                            .accessibilityIdentifier("training-preferences")
                            .accessibilityValue(showPreferences ? "已展开" : "已收起")
                            .disabled(busy)
                            if showPreferences {
                                Toggle("持续显示时间", isOn: $preferences.alwaysShowTime)
                                Picker("练习提醒", selection: $preferences.reminderSeconds) {
                                    Text("关闭").tag(0)
                                    ForEach([30, 45, 60, 90, 120], id: \.self) { seconds in
                                        Text(String(seconds) + " 秒").tag(seconds)
                                    }
                                }
                                ReminderSettings(preferences: $preferences)
                                weeklyPlanEditor
                                Picker("普通话音色", selection: $preferences.voiceID) {
                                    Text("自动选择").tag("")
                                    ForEach(TrainingVoice.availableVoices, id: \.identifier) { option in
                                        Text(option.name).tag(option.identifier)
                                    }
                                }
                                voicePreview
                                Text("未连接耳机时，设置页试听会使用手机扬声器。训练外放需在准备页单独开启。")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            Button("保存配置") { saveConfiguration() }
                                .disabled(busy || configuration.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
                        }
                        .disabled(busy)
                        .onChange(of: preferences) { _, _ in message = "点击保存配置后生效。" }
                        Section("离线训练知识") {
                            ForEach(TrainingKnowledge.resources) { resource in
                                DisclosureGroup(resource.title) {
                                    Text(resource.summary)
                                    Text("来源：\(resource.source)").font(.footnote).foregroundStyle(.secondary)
                                    Text(resource.url).font(.caption).textSelection(.enabled)
                                }
                            }
                            Text("内容在应用内离线提供；来源链接用于重新核验，不代表医疗建议。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Section("资料与隐私") {
                            Button(demo == nil ? "进入演示" : "退出演示") {
                                switchDemo(demo == nil)
                            }.disabled(busy)
                            .accessibilityIdentifier("toggle-demo")
                            if demo == nil, let session {
                                let unlockedRevision = revision
                                NavigationLink("加密备份与恢复") {
                                    BackupView(library: library, session: session,
                                               bookmark: $automaticBackupBookmark,
                                               autoStatus: automaticBackupStatus,
                                               enableAutomatic: { password in
                                                   guard revision == unlockedRevision else { return }
                                                   automaticBackupPassword = password
                                                   queueAutomaticBackup()
                                               },
                                               disableAutomatic: {
                                                   automaticBackupPassword = ""
                                                   automaticBackupTask?.cancel()
                                                   automaticBackupStatus = ""
                                               }) { updated in
                                        if revision == unlockedRevision {
                                            self.session = updated
                                            configuration = updated.snapshot.configurationName
                                            preferences = updated.snapshot.trainingPreferences ?? TrainingPreferences()
                                        }
                                    }
                                }
                            }
                            Button("立即锁定") { lock() }
                        }
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .navigationTitle("设置")
                    .toolbar { lockButton }
                }
              }
            }
            Divider()
            HStack(spacing: 0) {
                navigationButton(.home, title: "首页", icon: "house", id: "home")
                navigationButton(.history, title: "历史", icon: "clock", id: "history")
                navigationButton(.analysis, title: "分析", icon: "chart.xyaxis.line", id: "analysis")
                navigationButton(.settings, title: "设置", icon: "gearshape", id: "settings")
            }
            .padding(.horizontal, 8)
            .background(.background)
        }
    }

    private func navigationButton(_ target: Tab, title: String, icon: String, id: String) -> some View {
        Button { tab = target } label: {
            VStack(spacing: 3) {
                Image(systemName: icon)
                Text(title).font(.caption)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(tab == target ? tint : Color.secondary)
        .accessibilityIdentifier("tab-" + id)
        .accessibilityAddTraits(tab == target ? .isSelected : [])
    }

    private var lockButton: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(action: lock) { Label("锁定", systemImage: "lock") }
        }
    }

    private var voicePreview: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if voice.previewing {
                    voice.stop()
                } else {
                    voice.preview(voiceID: preferences.voiceID)
                }
            } label: {
                Label(voice.previewing ? "停止试听" : "试听当前音色",
                      systemImage: voice.previewing ? "stop.circle" : "play.circle")
                    .frame(minHeight: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("preview-voice")
            if !voice.status.isEmpty {
                Text(voice.status).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .onChange(of: preferences.voiceID) { _, _ in voice.clearPreview() }
        .onDisappear { voice.clearPreview() }
    }

    private func journalScreen(_ route: JournalDestination, library: LibrarySnapshot) -> some View {
        NavigationStack {
            Group {
                switch route {
                case .create(let context):
                    ActivityStart(followUp: context,
                                  timerAvailable: library.trainingDraft == nil && library.privateDraft == nil,
                                  navigate: { journal = $0 }, commit: commitJournal)
                case .items:
                    ItemManager(items: library.items ?? [], commit: commitJournal)
                case .live(let draft, let confirm):
                    PrivateTimer(activity: draft, confirm: confirm, commit: commitJournal)
                case .edit(let entry, let existing):
                    JournalEditor(entry: entry, existing: existing, items: library.items ?? [], commit: commitJournal)
                        .id(entry.id)
                }
            }
            .disabled(busy)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("返回") {
                        if case .items = route { journal = .create(nil) }
                        else { journal = nil }
                        journalError = ""
                    }.disabled(busy)
                }
                lockButton
            }
            .safeAreaInset(edge: .top) {
                VStack {
                    if demo != nil { Label("演示资料", systemImage: "flask") }
                    if !journalError.isEmpty { Text(journalError).foregroundStyle(.red) }
                }
            }
        }
    }

    private func commitJournal(_ change: JournalChange, next: JournalDestination?) {
        guard !busy, let session else { return }
        lastInteraction = ContinuousClock().now
        journalError = ""
        if var draft = demo {
            do {
                try draft.apply(change)
                demo = draft
                journal = next
                if next == nil { tab = .history }
            } catch { journalError = "保存失败，请核对活动时间和事件。" }
            return
        }
        if case .checkpoint(let draft) = change { pendingActivityID = draft.id }
        busy = true
        let request = revision
        let prior = trainingWrite
        trainingWrite = Task {
            await prior?.value
            do {
                let updated = try await library.applyJournal(change, key: session.key)
                guard revision == request else { return }
                self.session = updated
                journal = next
                if next == nil { tab = .history }
            } catch {
                guard revision == request else { return }
                journalError = "写入失败，请核对时间或重试。"
            }
            pendingActivityID = nil
            busy = false
        }
    }

    private func switchDemo(_ enable: Bool) {
        guard !busy else { return }
        if snapshot?.privateDraft != nil || snapshot?.trainingDraft != nil {
            message = "请先处理当前计时草稿。"
            tab = .settings
            return
        }
        demo = enable ? .demonstration : nil
        journalError = ""
        showPreferences = false
        configuration = snapshot?.configurationName ?? ""
        preferences = snapshot?.trainingPreferences ?? TrainingPreferences()
        message = ""
        tab = .home
    }

    private func primaryCredentialAction() {
        guard !busy, exists != nil else { return }
        if exists == false || recovering {
            guard LocalLibrary.validPassword(password), password == confirmation else {
                message = "请输入至少 6 个字符的密码，并确认两次输入一致。"
                return
            }
            guard !recovering || (canTryCredential() && !code.isEmpty) else {
                if code.isEmpty { message = "请输入独立恢复码。" }
                return
            }
            credentialAction = recovering ? .recover : .initialize
            proposedCode = UUID().uuidString
            codeRecorded = false
            message = ""
        } else {
            guard canTryCredential() else { return }
            let input = password
            password = ""
            performCredential(trackFailures: true) { try await library.unlock(password: input) }
        }
    }

    private func commitCredential(_ replacement: String) {
        guard !busy, codeRecorded else { return }
        let input = password
        let normalizedCode = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let action = credentialAction
        if action == .recover, !canTryCredential() { return }
        resetInputs()
        performCredential(trackFailures: action == .recover) {
            switch action {
            case .initialize:
                return try await library.create(password: input, recovery: replacement)
            case .recover:
                return try await library.recover(code: normalizedCode, newPassword: input,
                                                 replacement: replacement)
            }
        }
    }

    private func performCredential(trackFailures: Bool,
                                   _ action: @escaping () async throws -> LocalLibrary.Session) {
        busy = true
        message = ""
        let request = revision
        Task {
            do {
                await trainingWrite?.value
                let result = try await action()
                let available = await library.exists()
                exists = available
                guard revision == request else { return }
                guard phase == .active else {
                    busy = false
                    return
                }
                session = result
                if let draft = result.snapshot.privateDraft, draft.running, draft.id == returnToPrivateTimer {
                    journal = .live(draft, confirm: true)
                }
                returnToPrivateTimer = nil
                configuration = result.snapshot.configurationName
                preferences = result.snapshot.trainingPreferences ?? TrainingPreferences()
                recovering = false
                lastInteraction = ContinuousClock().now
                failures = 0
                retryAfter = 0
                busy = false
            } catch {
                guard revision == request else { return }
                if trackFailures {
                    failures = min(failures + 1, 12)
                    if failures >= 5 {
                        retryAfter = Date().timeIntervalSince1970 + min(300, Double(failures - 4) * 15)
                    }
                }
                busy = false
                message = "操作未完成。请核对凭据或稍后重试。"
                exists = await library.exists()
            }
        }
    }

    private func canTryCredential() -> Bool {
        let wait = retryAfter - Date().timeIntervalSince1970
        guard wait <= 0 else {
            message = "请在约 \(Int(wait.rounded(.up))) 秒后重试。"
            return false
        }
        return true
    }

    private func saveConfiguration() {
        let name = configuration.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !busy, !name.isEmpty, name.count <= 80 else {
            message = "请输入 1 到 80 个字符的配置名。"
            return
        }
        configurationFocused = false
        lastInteraction = ContinuousClock().now
        if var demo {
            demo.renameConfiguration(to: name)
            demo.trainingPreferences = preferences
            self.demo = demo
            message = "演示配置已保存。"
            return
        }
        guard let session else { return }
        var updated = session.snapshot
        updated.renameConfiguration(to: name)
        updated.trainingPreferences = preferences
        busy = true
        let request = revision
        Task {
            do {
                let result = try await library.save(updated, from: session)
                guard revision == request else { return }
                self.session = result
                message = "配置已保存。"
            } catch {
                guard revision == request else { return }
                message = "保存失败，原有配置仍可读取。"
            }
            busy = false
        }
    }

    private func openTraining() {
        guard !busy else { return }
        voice.reset()
        if coach.timeline == nil, let draft = snapshot?.trainingDraft { coach.restore(draft) }
        voice.voiceID = snapshot?.trainingPreferences?.voiceID ?? ""
        trainingNotice = ""
        trainingOpen = true
        lastInteraction = ContinuousClock().now
    }

    private func closeTraining() {
        guard coach.timeline == nil else { return }
        voice.reset()
        trainingOpen = false
        lastInteraction = ContinuousClock().now
    }

    private func checkpointTraining() {
        guard !trainingSaving, let checkpoint = coach.checkpoint() else { return }
        lastInteraction = ContinuousClock().now
        lastCheckpoint = coach.uptime
        if var demo {
            demo.trainingDraft = checkpoint
            self.demo = demo
            return
        }
        guard let key = session?.key else { return }
        queueTrainingWrite(final: false) {
            try await library.checkpointTraining(checkpoint, key: key)
        }
    }

    private func concludeTraining(_ save: Bool, keepEvent: Bool = false) {
        guard !trainingSaving, let timeline = coach.timeline else { return }
        if var demo {
            demo.trainingDraft = nil
            do {
                if save { try demo.storeEntry(.init(training: timeline)) }
                else if keepEvent, let event = timeline.resolvedReview.event {
                    try demo.storeEntry(.init(event: event))
                }
            } catch {
                trainingNotice = "事件保存失败，请重试。"
                return
            }
            self.demo = demo
            finishTrainingUI(save)
            return
        }
        guard let key = session?.key else { return }
        trainingSaving = true
        queueTrainingWrite(final: true, save: save) {
            try await library.completeTraining(timeline, save: save, key: key, keepEvent: keepEvent)
        }
    }

    private func queueTrainingWrite(final: Bool, save: Bool = false,
                                    _ operation: @escaping () async throws -> LocalLibrary.Session) {
        let prior = trainingWrite
        let request = revision
        trainingWrite = Task {
            await prior?.value
            do {
                let updated = try await operation()
                guard revision == request else { return }
                session = updated
                trainingNotice = ""
                if final { finishTrainingUI(save) }
            } catch {
                guard revision == request else { return }
                trainingSaving = false
                if final { followUp = nil }
                trainingNotice = "本次写入未完成。内容仍可重试；请先保留应用。"
            }
        }
    }

    private func finishTrainingUI(_ save: Bool) {
        coach.reset()
        voice.reset()
        trainingOpen = false
        trainingSaving = false
        trainingNotice = ""
        lastInteraction = ContinuousClock().now
        tab = save ? .history : .home
        if let followUp, save { journal = .create(followUp) }
        followUp = nil
    }

    private func clearCredentialProposal() {
        proposedCode = nil
        codeRecorded = false
    }

    private func resetInputs() {
        password = ""
        confirmation = ""
        code = ""
        clearCredentialProposal()
        message = ""
    }

    private func queueAutomaticBackup() {
        guard let session, !automaticBackupBookmark.isEmpty else { return }
        guard !automaticBackupPassword.isEmpty else {
            automaticBackupStatus = "待备份。请在加密备份页面验证本次会话。"
            return
        }
        automaticBackupTask?.cancel()
        let bookmark = automaticBackupBookmark
        let password = automaticBackupPassword
        let request = revision
        automaticBackupTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(500))
                try await library.writeAuthorizedAutomaticBackup(session: session, password: password, bookmark: bookmark)
                guard !Task.isCancelled, revision == request else { return }
                automaticBackupStatus = "已核验自动备份 · " + Date().formatted()
            } catch {
                guard !Task.isCancelled, revision == request else { return }
                automaticBackupStatus = "待备份。请核对目录授权，或手动导出。"
            }
        }
    }

    private func lock() {
        automaticBackupTask?.cancel()
        automaticBackupTask = nil
        automaticBackupPassword = ""
        automaticBackupStatus = ""
        if demo == nil, case .live(let draft, _) = journal, draft.running {
            returnToPrivateTimer = draft.id
        }
        if demo == nil, let key = session?.key, let id = pendingActivityID ?? snapshot?.privateDraft?.id {
            let prior = trainingWrite
            let now = Date()
            trainingWrite = Task {
                await prior?.value
                _ = try? await library.applyJournal(.leave(id, now), key: key)
            }
        }
        pendingActivityID = nil
        journal = nil
        journalError = ""
        followUp = nil
        voice.stop()
        if coach.interrupt() { checkpointTraining() }
        coach.reset()
        voice.reset()
        trainingOpen = false
        trainingSaving = false
        trainingNotice = ""
        revision += 1
        session = nil
        demo = nil
        configuration = ""
        preferences = TrainingPreferences()
        showPreferences = false
        recovering = false
        busy = false
        tab = .home
        resetInputs()
    }
}

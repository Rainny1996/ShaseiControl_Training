import SwiftUI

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
    @FocusState private var configurationFocused: Bool
    @State private var tab: Tab = .home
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
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                if unlocked, lastInteraction.duration(to: ContinuousClock().now) >= .seconds(60) { lock() }
            }
        }
        .onChange(of: phase) { _, next in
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
                    List {
                        if let entries = snapshot?.entries, !entries.isEmpty {
                            ForEach(entries) { entry in
                                HStack {
                                    Text(entry.title)
                                    Spacer()
                                    Text(entry.date, style: .date).foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            ContentUnavailableView("暂无记录", systemImage: "clock")
                        }
                    }.navigationTitle("历史")
                    .toolbar { lockButton }
                }
              case .analysis:
                NavigationStack {
                    ContentUnavailableView("暂无趋势", systemImage: "chart.xyaxis.line",
                                           description: Text("积累训练记录后查看。"))
                        .navigationTitle("分析")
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
                            Button("保存配置") { saveConfiguration() }
                                .disabled(busy || configuration.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
                        }
                        Section("资料与隐私") {
                            Button(demo == nil ? "进入演示" : "退出演示") {
                                switchDemo(demo == nil)
                            }.disabled(busy)
                            .accessibilityIdentifier("toggle-demo")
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

    private func switchDemo(_ enable: Bool) {
        guard !busy else { return }
        demo = enable ? .demonstration : nil
        configuration = snapshot?.configurationName ?? ""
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
                let result = try await action()
                let available = await library.exists()
                exists = available
                guard revision == request else { return }
                guard phase == .active else {
                    busy = false
                    return
                }
                session = result
                configuration = result.snapshot.configurationName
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
            demo.configurationName = name
            self.demo = demo
            message = "演示配置已保存。"
            return
        }
        guard let session else { return }
        var updated = session.snapshot
        updated.configurationName = name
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

    private func lock() {
        revision += 1
        session = nil
        demo = nil
        configuration = ""
        recovering = false
        busy = false
        tab = .home
        resetInputs()
    }
}

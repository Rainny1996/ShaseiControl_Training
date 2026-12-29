import HealthKit
import LocalAuthentication
import SwiftUI
import UniformTypeIdentifiers

@main @MainActor struct ProbeApp: App {
    var body: some Scene { WindowGroup { ProbeView() } }
}

struct ProbeFile: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    var bytes: Data
    init(bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws {
        guard let contents = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        bytes = contents
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

@MainActor struct ProbeView: View {
    @Environment(\.scenePhase) private var phase
    @StateObject private var audio = AudioProbe()
    @State private var password = ""
    @State private var backupPassword = ""
    @State private var fixture: Fixture?
    @State private var message = ""
    @State private var authentication = ""
    @State private var speaker = false
    @State private var headsetConfirmed = false
    @State private var exported: ProbeFile?
    @State private var exporting = false
    @State private var importing = false
    @State private var selectedBackup: Data?
    @State private var importStatus = "尚未选择文件。"
    @State private var training = true
    @State private var runningSince: TimeInterval?
    @AppStorage("probe.elapsed") private var elapsed: Double = 0
    @AppStorage("probe.hasClock") private var hasClock = false
    @AppStorage("probe.training") private var recordedTraining = true
    @AppStorage("probe.activityStart") private var activityStart: Double = 0
    @StateObject private var health = HealthProbe()
    @State private var healthDay = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()

    private var targetFile: URL {
        URL.applicationSupportDirectory.appendingPathComponent("jianxu-probe.dat")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("仅使用虚构资料") {
                    Text("构建 " + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"))
                    Text("用途: 验证能力与收集证据。请使用专用测试密码。")
                }
                Section("本机保护与重签") {
                    SecureField("测试库密码，至少 12 字节", text: $password)
                    Button("首次创建虚构资料") { create() }.disabled(fixture != nil)
                    Button("验证密码并读取") { open() }
                    Button("锁定测试资料") {
                        password = ""
                        backupPassword = ""
                        lock()
                        selectedBackup = nil
                        importStatus = "尚未选择文件。"
                        message = "已锁定。请输入测试库密码重新读取。"
                    }
                    Button("单独测试 Face ID") { testFaceID() }
                    Text(authentication)
                    if let fixture { Text("样本 \(fixture.marker.uuidString) · 2 轮 · 2 事件").textSelection(.enabled) }
                    Text(message)
                }
                if let fixture {
                    Section("跨安装加密文件") {
                        SecureField("独立测试备份密码", text: $backupPassword)
                        Button("导出虚构样本") {
                            do {
                                exported = ProbeFile(bytes: try FixtureVault.seal(fixture, password: backupPassword))
                                exporting = true
                            } catch { message = "无法生成测试文件。检查备份密码长度。" }
                        }
                    }
                }
                Section("加密文件校验与恢复") {
                    if fixture == nil { SecureField("独立测试备份密码", text: $backupPassword) }
                    Button("选择备份文件") { importing = true }
                    Text(importStatus)
                    Button("核验或恢复选中的文件") { verifyBackup() }
                        .disabled(selectedBackup == nil || backupPassword.isEmpty)
                    Text("已有本机样本时只校验。空库恢复前，请在上方输入新测试库密码。")
                }
                Section("音频输出探针") {
                    Text(audio.route)
                    Toggle("我已确认当前是自己的耳机", isOn: $headsetConfirmed)
                    Toggle("允许本次扬声器试听", isOn: $speaker)
                    Button("播放中性测试句") {
                        if headsetConfirmed || speaker { audio.play(allowSpeaker: speaker, allowHeadset: headsetConfirmed) }
                        speaker = false
                        headsetConfirmed = false
                    }
                    Button("试听并排队第二句") {
                        if headsetConfirmed || speaker {
                            audio.play(allowSpeaker: speaker, allowHeadset: headsetConfirmed, queueProbe: true)
                        }
                        speaker = false
                        headsetConfirmed = false
                    }
                    Button("停止并清空待播") {
                        audio.stop()
                        audio.result = "已停止并清空待播。"
                    }
                    Text(audio.result)
                }
                Section("计时探针") {
                    Toggle("正式训练：离屏暂停", isOn: $training).disabled(hasClock)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text("已计 \(Int(totalTime)) 秒")
                    }
                    Button(hasClock ? "继续当前计时" : "开始") { begin() }
                        .disabled(runningSince != nil || activityStart > 0)
                    Button("手动冻结") { freeze() }
                    Button("归零") {
                        freeze()
                        elapsed = 0
                        hasClock = false
                    }
                }
                BackupFolderProbe()
                SaveRecoveryProbe()
                DurableDraftProbe()
                Section("HealthKit 只读探针") {
                    DatePicker("对照日期", selection: $healthDay, displayedComponents: .date)
                        .disabled(health.busy)
                    Button("查询指定日期的健康汇总") { health.run(day: healthDay) }.disabled(health.busy)
                    ForEach(health.results, id: \.self) { Text($0) }
                }
            }
            .navigationTitle("间序验证")
            .accessibilityHidden(phase != .active)
        }
        .overlay {
            if phase != .active {
                Color(uiColor: .systemBackground).ignoresSafeArea().accessibilityHidden(true)
            }
        }
        .onAppear {
            if hasClock { training = recordedTraining }
            audio.interruption = {
                if recordedTraining { freeze() }
                speaker = false
                headsetConfirmed = false
            }
        }
        .onChange(of: phase) { _, newPhase in
            if newPhase != .active { lock() }
            if newPhase == .background {
                password = ""
                backupPassword = ""
                selectedBackup = nil
                importStatus = "尚未选择文件。"
            }
            if newPhase == .background, recordedTraining { freeze() }
        }
        .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
            if recordedTraining, runningSince != nil {
                elapsed = totalTime
                runningSince = ProcessInfo.processInfo.systemUptime
            }
        }
        .fileExporter(isPresented: $exporting, document: exported, contentType: .data,
                      defaultFilename: "jianxu-fixture.bin") { result in
            exported = nil
            if case .success = result { message = "测试文件已导出。" }
            else { message = "测试文件未导出。" }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { result in
            do {
                selectedBackup = try readBackup(try result.get())
                importStatus = "已选中文件。输入备份密码后点击核验。"
            } catch {
                selectedBackup = nil
                importStatus = "无法读取所选文件。请确认文件已下载、大小不超过 1 MB。"
            }
        }
    }

    private var totalTime: Double {
        if let start = runningSince {
            return elapsed + max(0, ProcessInfo.processInfo.systemUptime - start)
        }
        if activityStart > 0 { return elapsed + max(0, Date().timeIntervalSince1970 - activityStart) }
        return elapsed
    }

    private func begin() {
        if !hasClock {
            recordedTraining = training
            hasClock = true
        }
        if recordedTraining { runningSince = ProcessInfo.processInfo.systemUptime }
        else { activityStart = Date().timeIntervalSince1970 }
    }

    private func freeze() {
        elapsed = totalTime
        runningSince = nil
        activityStart = 0
    }

    private func lock() {
        fixture = nil
        message = ""
        speaker = false
        headsetConfirmed = false
        audio.stop()
    }

    private func create() {
        defer { password = "" }
        guard !FileManager.default.fileExists(atPath: targetFile.path) else {
            message = "本机已有样本，请验证原密码。"
            return
        }
        do {
            let sample = Fixture.sample()
            try save(sample)
            fixture = sample
            message = "已建立受保护测试文件。记下样本 ID 供升级前后核对。"
        } catch { message = "创建失败。检查密码长度及文件权限。" }
    }

    private func save(_ sample: Fixture) throws {
        try FileManager.default.createDirectory(at: targetFile.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FixtureVault.seal(sample, password: password)
            .write(to: targetFile, options: [.atomic, .completeFileProtection])
    }

    private func open() {
        defer { password = "" }
        do {
            fixture = try FixtureVault.open(Fixture.self, data: Data(contentsOf: targetFile), password: password)
            message = "已验证并读取。"
        } catch {
            fixture = nil
            message = "读取失败。原文件保留。"
        }
    }

    private func readBackup(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey])
        guard values.isRegularFile == true else { throw FixtureVault.Failure.invalid }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let contents = try handle.read(upToCount: 1_048_577) ?? Data()
        guard !contents.isEmpty && contents.count <= 1_048_576 else {
            throw FixtureVault.Failure.invalid
        }
        return contents
    }

    private func verifyBackup() {
        guard let selectedBackup else { return }
        defer {
            password = ""
            backupPassword = ""
        }
        let imported: Fixture
        do {
            imported = try FixtureVault.open(Fixture.self, data: selectedBackup, password: backupPassword)
        } catch {
            importStatus = "校验失败。文件格式、完整性或备份密码无法验证。"
            return
        }
        if FileManager.default.fileExists(atPath: targetFile.path) {
            importStatus = "文件通过校验 · 样本尾号 " + String(imported.marker.uuidString.suffix(8))
        } else if password.isEmpty {
            importStatus = "文件通过校验。填写新测试库密码后可在空库恢复。"
        } else {
            do {
                try save(imported)
                fixture = imported
                importStatus = "空库已恢复。请核对样本 ID。"
            } catch {
                importStatus = "文件通过校验，但写入测试库失败。请检查密码长度和文件权限。"
            }
        }
    }

    private func testFaceID() {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error),
              context.biometryType == .faceID else {
            authentication = "目前无法启动 Face ID。"
            return
        }
        context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                               localizedReason: "验证测试包能否调用 Face ID") { success, _ in
            Task { @MainActor in
                authentication = success ? "Face ID 成功。资料仍需测试库密码。" : "验证取消或失败。"
            }
        }
    }
}

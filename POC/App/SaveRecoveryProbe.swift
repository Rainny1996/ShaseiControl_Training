import SwiftUI
import UniformTypeIdentifiers

private struct RecoveryEnvelope: Codable {
    let passwordCopy: Data
    let recoveryCopy: Data

    static func make(_ sample: Fixture, password: String, code: String) throws -> Self {
        Self(passwordCopy: try FixtureVault.seal(sample, password: password),
             recoveryCopy: try FixtureVault.seal(sample, password: code))
    }
}

@MainActor struct SaveRecoveryProbe: View {
    @Environment(\.scenePhase) private var phase
    @State private var password = ""
    @State private var recoveryCode = ""
    @State private var issuedCode: String?
    @State private var pending: Fixture?
    @State private var saveStatus = ""
    @State private var recoveryStatus = ""

    private let directory = URL.applicationSupportDirectory
        .appendingPathComponent("proof-save-recovery", isDirectory: true)
    private var recoveryFile: URL { directory.appendingPathComponent("recovery.dat") }
    private var retryFile: URL { directory.appendingPathComponent("retry.dat") }

    var body: some View {
        Section("合成样本的保存重试") {
            SecureField("专用测试密码，至少 12 字节", text: $password)
            Button("模拟保存失败") { simulateFailure() }
                .disabled(pending != nil)
            Button("重试同一份草稿") { retry() }
                .disabled(pending == nil)
            Text(saveStatus)
        }
        Section("独立恢复码探针") {
            Text("使用上方专用测试密码。重设时在上方输入新密码。")
            Button("首次创建恢复样本") { createRecovery() }
            if let issuedCode {
                Text("本次恢复码：")
                Text(issuedCode).textSelection(.enabled)
                Button("已记录，隐藏恢复码") { self.issuedCode = nil }
            }
            SecureField("输入已记录的恢复码", text: $recoveryCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("用恢复码重设密码") { recover() }
            Button("用密码读取恢复样本") { readRecovery() }
            Text(recoveryStatus)
        }
        .onChange(of: phase) { _, newPhase in
            if newPhase != .active {
                password = ""
                recoveryCode = ""
                issuedCode = nil
                recoveryStatus = ""
                saveStatus = pending == nil ? "" : "有一份合成草稿待重试。"
            }
        }
    }

    private func write(_ bytes: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try bytes.write(to: file, options: [.atomic, .completeFileProtection])
    }

    private func simulateFailure() {
        do {
            if !FileManager.default.fileExists(atPath: retryFile.path) {
                try write(FixtureVault.seal(Fixture.sample(), password: password), to: retryFile)
            }
            let committed = try Data(contentsOf: retryFile)
            _ = try FixtureVault.open(Fixture.self, data: committed, password: password)
            let draft = Fixture.sample()
            // Fault injection stops at the commit boundary. The durable file is never opened for writing.
            _ = try FixtureVault.seal(draft, password: password)
            guard try Data(contentsOf: retryFile) == committed else { throw FixtureVault.Failure.invalid }
            pending = draft
            saveStatus = "模拟写入失败。原文件不变，待重试样本：(draft.marker.uuidString)"
        } catch { saveStatus = "未启动模拟。请核对测试密码和本机写入权限。" }
    }

    private func retry() {
        guard let pending else { return }
        do {
            let committed = try Data(contentsOf: retryFile)
            _ = try FixtureVault.open(Fixture.self, data: committed, password: password)
            try write(FixtureVault.seal(pending, password: password), to: retryFile)
            let restored = try FixtureVault.open(Fixture.self, data: Data(contentsOf: retryFile), password: password)
            guard restored.marker == pending.marker, restored.eventIDs == pending.eventIDs,
                  restored.roundSeconds == pending.roundSeconds else { throw FixtureVault.Failure.invalid }
            self.pending = nil
            saveStatus = "重试成功并读回同一样本：(restored.marker.uuidString)"
        } catch { saveStatus = "重试失败，合成草稿仍待保存。" }
    }

    private func createRecovery() {
        defer { password = "" }
        guard !FileManager.default.fileExists(atPath: recoveryFile.path) else {
            recoveryStatus = "恢复样本已存在，可读取或用恢复码重设。"
            return
        }
        do { try replaceRecovery(with: .sample()) }
        catch { recoveryStatus = "创建失败，请核对测试密码和权限。" }
    }

    private func recover() {
        defer {
            recoveryCode = ""
            password = ""
        }
        do {
            let old = try JSONDecoder().decode(RecoveryEnvelope.self, from: Data(contentsOf: recoveryFile))
            let code = recoveryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let sample = try FixtureVault.open(Fixture.self, data: old.recoveryCopy, password: code)
            try replaceRecovery(with: sample)
        } catch { recoveryStatus = "重设失败。请核对恢复码和新密码。" }
    }

    private func replaceRecovery(with sample: Fixture) throws {
        let code = UUID().uuidString
        let updated = try RecoveryEnvelope.make(sample, password: password, code: code)
        try write(JSONEncoder().encode(updated), to: recoveryFile)
        issuedCode = code
        recoveryStatus = "样本 ID：(sample.marker.uuidString)。请另记本次恢复码。"
    }

    private func readRecovery() {
        defer { password = "" }
        do {
            let envelope = try JSONDecoder().decode(RecoveryEnvelope.self, from: Data(contentsOf: recoveryFile))
            let sample = try FixtureVault.open(Fixture.self, data: envelope.passwordCopy, password: password)
            recoveryStatus = "读取成功：(sample.marker.uuidString)"
        } catch { recoveryStatus = "读取失败，恢复样本保持原样。" }
    }
}

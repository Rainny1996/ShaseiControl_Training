import SwiftUI

@MainActor struct DurableDraftProbe: View {
    @Environment(\.scenePhase) private var phase
    @State private var password = ""
    @State private var status = ""
    private let root = URL.applicationSupportDirectory
        .appendingPathComponent("proof-durable-draft", isDirectory: true)
    private var draft: URL { root.appendingPathComponent("draft.dat") }
    private var committed: URL { root.appendingPathComponent("saved.dat") }
    private var blocker: URL { root.appendingPathComponent("write-blocker") }

    var body: some View {
        Section("草稿跨重启与文件写入错误") {
            SecureField("专用草稿测试密码，至少 12 字节", text: $password)
            Button("创建或读取持久草稿") { run(loadOrCreate) }
            Button("触发真实文件写入错误") { run(failWrite) }
            Button("按原样本重试保存") { run(retry) }
            Text(status)
        }
        .onChange(of: phase) { _, next in
            if next != .active {
                password = ""
                status = ""
            }
        }
    }

    private func run(_ action: () throws -> String) {
        do { status = try action() }
        catch {
            let detail = error as NSError
            status = "操作未完成。请检查测试密码或文件状态（(detail.domain) (detail.code)）。"
        }
    }

    private func read(_ at: URL) throws -> Fixture {
        try FixtureVault.open(Fixture.self, data: Data(contentsOf: at), password: password)
    }

    private func write(_ bytes: Data, at url: URL) throws {
        try bytes.write(to: url, options: [.atomic, .completeFileProtection])
    }

    private func loadOrCreate() throws -> String {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: draft.path) {
            let sample = Fixture.sample()
            try write(FixtureVault.seal(sample, password: password), at: draft)
        }
        let sample = try read(draft)
        return "从本机草稿读回：(sample.marker.uuidString)。"
    }

    private func failWrite() throws -> String {
        let savedDraft = try Data(contentsOf: draft)
        let sample = try read(draft)
        let manager = FileManager.default
        let oldOutput = manager.fileExists(atPath: committed.path) ? try Data(contentsOf: committed) : nil
        try write(Data([0]), at: blocker)
        do {
            try write(savedDraft, at: blocker.appendingPathComponent("cannot-write.dat"))
        } catch {
            let failure = error as NSError
            let currentOutput = manager.fileExists(atPath: committed.path) ? try Data(contentsOf: committed) : nil
            guard try Data(contentsOf: draft) == savedDraft, currentOutput == oldOutput else {
                throw FixtureVault.Failure.invalid
            }
            return "系统写入失败（(failure.domain) (failure.code)）。旧提交与草稿未变：(sample.marker.uuidString)。"
        }
        throw FixtureVault.Failure.invalid
    }

    private func retry() throws -> String {
        let sample = try read(draft)
        if FileManager.default.fileExists(atPath: committed.path) {
            let existing = try read(committed)
            guard same(existing, sample) else { throw FixtureVault.Failure.invalid }
            return "同一样本已保存，没有再次写入：(existing.marker.uuidString)。"
        }
        try write(Data(contentsOf: draft), at: committed)
        let confirmed = try read(committed)
        guard same(confirmed, sample) else { throw FixtureVault.Failure.invalid }
        return "重试并读回同一样本：(confirmed.marker.uuidString)。再次重试将核验已有提交。"
    }

    private func same(_ a: Fixture, _ b: Fixture) -> Bool {
        a.marker == b.marker && a.eventIDs == b.eventIDs && a.roundSeconds == b.roundSeconds
    }
}

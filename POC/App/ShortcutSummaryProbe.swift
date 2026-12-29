import SwiftUI
import UniformTypeIdentifiers

private struct ShortcutSummary: Decodable {
    let version: Int
    let collectedAt: Date
    let workoutMinutes: Int?
    let sleepMinutes: Int?
    let steps: Int?
    let activeKilocalories: Int?

    var isValid: Bool {
        version == 1 && collectedAt <= Date().addingTimeInterval(300)
            && [workoutMinutes, sleepMinutes, steps, activeKilocalories].allSatisfy { value in
                value.map { $0 >= 0 } ?? true
            }
    }
}

struct ShortcutSummaryProbe: View {
    @Environment(\.scenePhase) private var phase
    @State private var selecting = false
    @State private var preview: ShortcutSummary?
    @State private var status = "等待快捷指令生成的本机文件。"

    var body: some View {
        Section("快捷指令摘要交接") {
            Button("选择快捷指令摘要文件") { selecting = true }
            Text(status)
            if let preview {
                Text(preview.collectedAt.formatted())
                Text("运动（分钟）：" + display(preview.workoutMinutes))
                Text("睡眠（分钟）：" + display(preview.sleepMinutes))
                Text("步数：" + display(preview.steps))
                Text("活动能量（千卡）：" + display(preview.activeKilocalories))
                Button("清空预览") { clear() }
            }
        }
        .fileImporter(isPresented: $selecting, allowedContentTypes: [.item]) { result in
            preview = nil
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw FixtureVault.Failure.invalid
                }
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let data = try file.read(upToCount: 16_385) ?? Data()
                guard data.count <= 16_384 else { throw FixtureVault.Failure.invalid }
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let summary = try decoder.decode(ShortcutSummary.self, from: data)
                guard summary.isValid else { throw FixtureVault.Failure.invalid }
                preview = summary
                status = "来自快捷指令文件。仅预览；复测后可删除来源副本。"
            } catch {
                status = "摘要未导入。请核对 JSON、版本、采集时间与非负整数。"
            }
        }
        .onChange(of: phase) { _, newPhase in
            if newPhase == .background { clear() }
        }
    }

    private func clear() {
        preview = nil
        status = "等待快捷指令生成的本机文件。"
    }

    private func display(_ value: Int?) -> String {
        value.map(String.init) ?? "未获取"
    }
}

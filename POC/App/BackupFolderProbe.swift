import Foundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor struct BackupFolderProbe: View {
    @Environment(\.scenePhase) private var phase
    @AppStorage("probe.backup.folderBookmark") private var bookmark = Data()
    @AppStorage("probe.backup.folderID") private var folderID = ""
    @State private var choosingFolder = false
    @State private var password = ""
    @State private var status = "请选择测试目录。"

    var body: some View {
        Section("备份目录探针") {
            Button("选择外部测试目录") { choosingFolder = true }
            Button("检查已保存的目录授权") {
                run {
                    try withFolder { directory in
                        let scoped = directory.startAccessingSecurityScopedResource()
                        defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
                        try verifyFolder(directory)
                        return "目录可读取，可以检查备份文件。"
                    }
                }
            }.disabled(bookmark.isEmpty)
            SecureField("专用测试备份密码，至少 12 字节", text: $password)
            Button("执行轮换与写入失败测试") {
                let input = password
                password = ""
                run {
                    try withFolder { base in
                        try BackupRotationProbe.run(base: base, folderID: folderID, password: input)
                    }
                }
            }.disabled(bookmark.isEmpty || password.utf8.count < 12)
            Button("清除本机目录授权记录") {
                bookmark = Data()
                status = "已清除本机授权记录。目录中的测试文件仍可在文件 App 中处理。"
            }.disabled(bookmark.isEmpty)
            Text(status)
        }
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
            run {
                let folder = try result.get()
                let access = folder.startAccessingSecurityScopedResource()
                defer { if access { folder.stopAccessingSecurityScopedResource() } }
                try verifyFolder(folder)
                if UUID(uuidString: folderID) == nil { folderID = UUID().uuidString }
                bookmark = try folder.bookmarkData(options: .minimalBookmark,
                                                   includingResourceValuesForKeys: nil,
                                                   relativeTo: nil)
                return "已保存目录授权。可以退出应用，重开后再检查。"
            }
        }
        .onChange(of: phase) { _, newPhase in
            if newPhase != .active { password = "" }
        }
    }

    private func withFolder<T>(_ action: (URL) throws -> T) throws -> T {
        var stale = false
        let folder = try URL(resolvingBookmarkData: bookmark, options: .withoutUI,
                             relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale else { throw BackupRotationProbe.Failure.stale }
        return try action(folder)
    }

    private func verifyFolder(_ folder: URL) throws {
        guard try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw BackupRotationProbe.Failure.invalidFolder
        }
        _ = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    }

    private func run(_ action: () throws -> String) {
        do { status = try action() }
        catch BackupRotationProbe.Failure.stale { status = "目录授权已过期，请重新选择。" }
        catch BackupRotationProbe.Failure.invalidFolder { status = "请选择可读取的文件夹。" }
        catch BackupRotationProbe.Failure.verification { status = "测试失败：副本数量、日期或内容不一致。" }
        catch { status = "无法完成测试。请核对目录权限和测试密码。" }
    }
}

enum BackupRotationProbe {
    enum Failure: Error { case stale, invalidFolder, verification, simulatedWriteFailure }

    static func run(base: URL, folderID: String, password: String) throws -> String {
        guard UUID(uuidString: folderID) != nil else { throw Failure.invalidFolder }
        let scoped = base.startAccessingSecurityScopedResource()
        defer { if scoped { base.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<String, Error>?
        NSFileCoordinator().coordinate(writingItemAt: base, options: [],
                                       error: &coordinationError) { folder in
            result = Result {
                try exercise(in: folder, folderID: folderID, password: password)
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw Failure.invalidFolder }
        return try result.get()
    }

    private static func exercise(in base: URL, folderID: String, password: String) throws -> String {
        let root = base.appendingPathComponent("JianXu-POC-" + folderID, isDirectory: true)
        let test = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: test, withIntermediateDirectories: true)
        let manualURL = test.appendingPathComponent("manual-test.bin")
        let fixture = Fixture.sample()
        let manual = try FixtureVault.seal(fixture, password: password)
        try manual.write(to: manualURL, options: .atomic)
        let firstDays = ["2000-01-01", "2000-01-02", "2000-01-03"]

        for day in firstDays {
            try write(fixture, day: day, folder: test, password: password)
        }
        let replacement = Fixture.sample()
        try write(replacement, day: firstDays[2], folder: test, password: password)
        let before = try snapshot(test, days: firstDays)
        let nextDay = "2000-01-04"
        do {
            try write(fixture, day: nextDay, folder: test, password: password, simulateFailure: true)
            throw Failure.verification
        } catch Failure.simulatedWriteFailure {
            guard try snapshot(test, days: firstDays) == before,
                  !manager.fileExists(atPath: url(for: nextDay, folder: test).path) else {
                throw Failure.verification
            }
        }
        try write(fixture, day: nextDay, folder: test, password: password)
        let finalDays = Array(firstDays.dropFirst()) + [nextDay]
        let expectedNames = Set(finalDays.map { url(for: $0, folder: test).lastPathComponent }
                                + [manualURL.lastPathComponent])
        let found = try Set(manager.contentsOfDirectory(atPath: test.path))
        guard found == expectedNames, try Data(contentsOf: manualURL) == manual else {
            throw Failure.verification
        }
        let thirdDay = try FixtureVault.open(Fixture.self,
            data: Data(contentsOf: url(for: firstDays[2], folder: test)), password: password)
        guard thirdDay.marker == replacement.marker else { throw Failure.verification }
        return "通过：同日更新；模拟写入失败时旧文件不变；只保留最近 3 个自动日期；手动副本保留。"
    }

    private static func snapshot(_ folder: URL, days: [String]) throws -> [Data] {
        try days.map { try Data(contentsOf: url(for: $0, folder: folder)) }
    }

    private static func url(for day: String, folder: URL) -> URL {
        folder.appendingPathComponent("auto-" + day + ".bin")
    }

    private static func write(_ fixture: Fixture, day: String, folder: URL, password: String,
                              simulateFailure: Bool = false) throws {
        let data = try FixtureVault.seal(fixture, password: password)
        _ = try FixtureVault.open(Fixture.self, data: data, password: password)
        if simulateFailure { throw Failure.simulatedWriteFailure }
        // Each exercise has a fresh folder. Only exact names from five probe writes are eligible.
        let destination = url(for: day, folder: folder)
        try data.write(to: destination, options: .atomic)
        let verified = try FixtureVault.open(Fixture.self, data: Data(contentsOf: destination),
                                             password: password)
        guard verified.marker == fixture.marker else { throw Failure.verification }
        let candidates = ["2000-01-01", "2000-01-02", "2000-01-03", "2000-01-04"]
            .map { url(for: $0, folder: folder) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        for obsolete in candidates.dropLast(3) {
            try FileManager.default.removeItem(at: obsolete)
        }
    }
}

import SwiftUI
import UniformTypeIdentifiers

private struct BackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.data]
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct BackupView: View {
    let library: LocalLibrary
    let session: LocalLibrary.Session
    @Binding var bookmark: Data
    let autoStatus: String
    let enableAutomatic: (String) -> Void
    let disableAutomatic: () -> Void
    let restored: (LocalLibrary.Session) -> Void
    @State private var applicationPassword = ""
    @State private var backupPassword = ""
    @State private var exporting = false
    @State private var importing = false
    @State private var choosingFolder = false
    @State private var document: BackupDocument?
    @State private var backup: LocalLibrary.Backup?
    @State private var preview: LocalLibrary.RestorePreview?
    @State private var selected = Set<UUID>()
    @State private var includeSettings = false
    @State private var message = ""
    @State private var busy = false

    var body: some View {
        Form {
            Section("加密备份") {
                SecureField("应用密码", text: $applicationPassword)
                SecureField("独立备份密码（至少 12 字节）", text: $backupPassword)
                Button("验证并导出备份") { export() }.disabled(busy)
                Button("选择备份并预览") { importing = true }.disabled(busy || backupPassword.isEmpty)
            }
            Section("自动备份") {
                Button(bookmark.isEmpty ? "选择备份目录" : "重新选择备份目录") { choosingFolder = true }
                    .disabled(busy)
                if !bookmark.isEmpty {
                    Button("验证并启用本次会话的自动备份") { authorizeAutomatic() }.disabled(busy)
                    Button("关闭自动备份") { disableAutomatic(); bookmark = Data() }.disabled(busy)
                    if !autoStatus.isEmpty { Text(autoStatus) }
                }
            }
            if let preview, let backup {
                Section("恢复预览") {
                    Text("相同 \(preview.identical) 条 · 冲突 \(preview.conflicts) 条 · 可恢复 \(preview.selected.count) 条")
                    ForEach(preview.selected) { row in
                        Toggle(row.title + " · " + row.moment.label, isOn: Binding(
                            get: { selected.contains(row.id) },
                            set: { if $0 { selected.insert(row.id) } else { selected.remove(row.id) } }
                        ))
                        if let events = preview.reconnected[row.id] {
                            Text("恢复后将重新关联 \(events.count) 条独立事件，保留本机修正后的时间。")
                                .font(.footnote)
                        }
                    }
                    if session.snapshot.entries.isEmpty, (session.snapshot.items ?? []).isEmpty,
                       preview.conflicts == 0, selected == Set(backup.library.entries.map(\.id)) {
                        Toggle("同时恢复配置、语音偏好、物品和标签", isOn: $includeSettings)
                    }
                    Button("确认恢复") { restore(backup) }
                        .disabled(busy || (selected.isEmpty && !includeSettings))
                }
            }
            if !message.isEmpty { Text(message) }
        }
        .navigationTitle("加密备份与恢复")
        .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            do {
                guard let root = try result.get().first else { return }
                let access = root.startAccessingSecurityScopedResource()
                defer { if access { root.stopAccessingSecurityScopedResource() } }
                let location = LocalLibrary.BackupLocation(bookmark: try root.bookmarkData(options: .minimalBookmark),
                                                           directoryID: UUID())
                let directory = root.appendingPathComponent(location.name, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                let saved = try JSONEncoder().encode(location)
                disableAutomatic()
                bookmark = saved
                message = "目录已选择。请输入密码启用本次会话。"
            } catch { message = "无法使用所选目录。" }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .data, defaultFilename: "JianXu-backup") { result in
            document = nil
            if case .success = result { message = "备份已导出。" }
            else { message = "备份导出未完成。" }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
            guard case .success(let url) = result else { return }
            inspect(url)
        }
    }

    private func export() {
        busy = true
        Task {
            defer { busy = false; applicationPassword = ""; backupPassword = "" }
            do {
                let data = try await library.makeBackup(session: session, applicationPassword: applicationPassword,
                                                        backupPassword: backupPassword)
                document = BackupDocument(data: data)
                exporting = true
            } catch { message = "无法生成备份，请核对应用密码与独立备份密码。" }
        }
    }

    private func authorizeAutomatic() {
        busy = true
        Task {
            defer { busy = false; applicationPassword = ""; backupPassword = "" }
            do {
                _ = try await library.makeBackup(session: session, applicationPassword: applicationPassword,
                                                 backupPassword: backupPassword)
                enableAutomatic(backupPassword)
            } catch { message = "无法验证，请核对应用密码与独立备份密码。" }
        }
    }

    private func inspect(_ url: URL) {
        busy = true
        backup = nil
        preview = nil
        selected = []
        includeSettings = false
        message = ""
        Task {
            defer { busy = false; backupPassword = "" }
            do {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
                guard let size, size <= 64 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
                let candidate = try await library.inspectBackup(Data(contentsOf: url), password: backupPassword)
                let result = await library.previewRestore(candidate, into: session.snapshot)
                backup = candidate
                preview = result
                selected = Set(result.selected.map(\.id))
            } catch { message = "无法读取备份，请核对文件和备份密码。" }
        }
    }

    private func restore(_ backup: LocalLibrary.Backup) {
        busy = true
        Task {
            defer { busy = false; applicationPassword = "" }
            do {
                restored(try await library.restore(backup, selected: selected, session: session,
                                                   applicationPassword: applicationPassword,
                                                   includeSettings: includeSettings &&
                                                       selected == Set(backup.library.entries.map(\.id))))
                self.backup = nil
                preview = nil
                message = "选中的记录已恢复。"
            } catch { message = "恢复未完成，请核对密码、当前草稿和本机资料后重新预览。" }
        }
    }
}

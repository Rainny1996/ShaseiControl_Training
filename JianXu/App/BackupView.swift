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
    let restored: (LocalLibrary.Session) -> Void
    @State private var applicationPassword = ""
    @State private var backupPassword = ""
    @State private var exporting = false
    @State private var importing = false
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
            if let preview, let backup {
                Section("恢复预览") {
                    Text("相同 \(preview.identical) 条 · 冲突 \(preview.conflicts) 条 · 可恢复 \(preview.selected.count) 条")
                    ForEach(preview.selected) { row in
                        Toggle(row.title + " · " + row.moment.label, isOn: Binding(
                            get: { selected.contains(row.id) },
                            set: { if $0 { selected.insert(row.id) } else { selected.remove(row.id) } }
                        ))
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

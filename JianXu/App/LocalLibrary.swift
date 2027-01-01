import CryptoKit
import Foundation

struct LibrarySnapshot: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Identifiable, Sendable {
        var id: UUID
        var date: Date
        var title: String
        var training: TrainingTimeline? = nil
        var activity: PrivateActivity?
        var standalone: PersonalEvent?
        var revisions: [Entry]?
        var editedAt: Date?
    }

    var configurationName = "默认配置"

    mutating func renameConfiguration(to name: String) {
        guard name != configurationName else { return }
        for index in entries.indices {
            guard let record = entries[index].training else { continue }
            let original = entries[index].revisions?.first?.training?.configuration
            let custom = record.customConfigurationLabel ?? (original != nil && original != record.configuration)
            if !custom {
                entries[index].training?.configuration = name
                entries[index].training?.customConfigurationLabel = false
            }
        }
        trainingDraft?.timeline.configuration = name
        configurationName = name
    }
    var trainingPreferences: TrainingPreferences?
    var entries: [Entry] = []
    var trainingDraft: TrainingCheckpoint? = nil
    var privateDraft: PrivateActivity?
    var items: [JournalItem]?

    static let demonstration: Self = {
        let now = Date()
        var entries: [Entry] = []
        for day in 1...5 {
            let date = now.addingTimeInterval(-Double(day) * 86400)
            var item = TrainingTimeline(date: date, configuration: "演示配置", condition: .plain)
            item.addElapsed(Double(27 + day))
            item.switchPhase()
            item.addElapsed(10)
            item.switchPhase()
            item.addElapsed(Double(57 + day))
            item.switchPhase()
            item.finish(at: date.addingTimeInterval(item.effectiveSeconds), ending: .ordinary)
            entries.append(Entry(id: item.id, date: date, title: "个人训练", training: item))
        }
        let sample = PrivateActivity(kind: .solo, live: false, at: now.addingTimeInterval(-6 * 86400))
        entries.append(Entry(activity: sample))
        return Self(configurationName: "演示配置", trainingPreferences: TrainingPreferences(adaptive: true),
                    entries: entries)
    }()
}

actor LocalLibrary {
    struct Backup: Codable, Sendable {
        let format: String
        let version: Int
        let library: LibrarySnapshot
    }

    private static let backupLimit = 64 * 1024 * 1024

    struct BackupLocation: Codable, Sendable {
        let bookmark: Data
        let directoryID: UUID
        var name: String { "JianXu-" + directoryID.uuidString }
    }

    func writeAutomaticBackup(session: Session, applicationPassword: String, backupPassword: String,
                              folder: URL, date: Date = Date()) throws {
        let data = try makeBackup(session: session, applicationPassword: applicationPassword,
                                  backupPassword: backupPassword)
        try rotateBackup(data, backupPassword: backupPassword, folder: folder, date: date)
    }

    func writeAuthorizedAutomaticBackup(session: Session, password: String, bookmark: Data) throws {
        let latest = try open(read().snapshot, key: session.key)
        var stale = false
        let location = try JSONDecoder().decode(BackupLocation.self, from: bookmark)
        let folder = try URL(resolvingBookmarkData: location.bookmark, options: .withoutUI,
                             relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale else { throw Failure.staleSession }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        let data = try encodeBackup(latest, password: password)
        try rotateBackup(data, backupPassword: password,
                         folder: folder.appendingPathComponent(location.name, isDirectory: true), date: Date())
    }

    private func rotateBackup(_ data: Data, backupPassword: String, folder: URL, date: Date) throws {
        let calendar = Calendar(identifier: .gregorian)
        let day = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = day.year, let month = day.month, let date = day.day else { throw Failure.malformed }
        let name = String(format: "auto-%04d-%02d-%02d.bin", year, month, date)
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var operation: Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: folder, options: [], error: &coordinationError) { directory in
            operation = Result {
                let destination = directory.appendingPathComponent(name)
                let staging = directory.appendingPathComponent(UUID().uuidString)
                let manager = FileManager.default
                defer { try? manager.removeItem(at: staging) }
                try data.write(to: staging, options: .atomic)
                _ = try inspectBackup(Data(contentsOf: staging), password: backupPassword)
                if manager.fileExists(atPath: destination.path) {
                    _ = try manager.replaceItemAt(destination, withItemAt: staging)
                } else {
                    try manager.moveItem(at: staging, to: destination)
                }
                let managed = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
                    .filter {
                        $0.lastPathComponent.range(of: #"^auto-[0-9]{4}-[0-9]{2}-[0-9]{2}\.bin$"#,
                                                  options: .regularExpression) != nil &&
                        (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                    }
                    .sorted { $0.lastPathComponent > $1.lastPathComponent }
                for old in managed.dropFirst(3) { try manager.removeItem(at: old) }
            }
        }
        if let coordinationError { throw coordinationError }
        guard let operation else { throw Failure.malformed }
        try operation.get()
    }

    func makeBackup(session: Session, applicationPassword: String, backupPassword: String) throws -> Data {
        let verified = try unlock(password: applicationPassword)
        guard verified.key == session.key, Self.validPassword(backupPassword),
              backupPassword.utf8.count >= 12, backupPassword != applicationPassword else {
            throw Failure.invalidPassword
        }
        return try encodeBackup(verified.snapshot, password: backupPassword)
    }

    private func encodeBackup(_ source: LibrarySnapshot, password: String) throws -> Data {
        var snapshot = source
        snapshot.trainingDraft = nil
        snapshot.privateDraft = nil
        let data = try CredentialCipher.seal(
            Backup(format: "com.jianxu.backup", version: 1, library: snapshot), password: password)
        guard data.count <= Self.backupLimit else { throw Failure.malformed }
        return data
    }

    func inspectBackup(_ data: Data, password: String) throws -> Backup {
        let backup = try CredentialCipher.open(Backup.self, data: data, password: password,
                                               maximumSize: Self.backupLimit)
        let snapshot = backup.library
        let events = snapshot.entries.flatMap(\.events)
        guard backup.format == "com.jianxu.backup", backup.version == 1,
              snapshot.trainingDraft == nil, snapshot.privateDraft == nil,
              Set(snapshot.entries.map(\.id)).count == snapshot.entries.count,
              Set(events.map(\.id)).count == events.count,
              snapshot.entries.allSatisfy({ $0.activity?.validation == nil }) else {
            throw Failure.malformed
        }
        return backup
    }

    struct RestorePreview: Sendable {
        let selected: [LibrarySnapshot.Entry]
        let identical: Int
        let conflicts: Int
        let items: [JournalItem]
        let reconnected: [UUID: Set<UUID>]
    }

    func previewRestore(_ backup: Backup, into snapshot: LibrarySnapshot) -> RestorePreview {
        let local = Dictionary(snapshot.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let localItems = Dictionary((snapshot.items ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let backupItems = Dictionary((backup.library.items ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let eventIDs = Set(snapshot.entries.flatMap(\.events).map(\.id))
        var identical = 0
        var conflicts = 0
        var needed = Set<UUID>()
        var selected: [LibrarySnapshot.Entry] = []
        var reconnected: [UUID: Set<UUID>] = [:]
        for entry in backup.library.entries {
            if local[entry.id] == entry {
                identical += 1
                continue
            }
            let backgrounds = ([entry] + (entry.revisions ?? [])).map(\.background)
            let references = backgrounds.flatMap { $0.items + ($0.tagIDs ?? []) }
            let overlaps = entry.events.filter { eventIDs.contains($0.id) }
            var candidate = entry
            guard local[entry.id] == nil, overlaps.allSatisfy({ event in
                      guard let retained = local[event.id]?.standalone, retained.source == event.source,
                            entry.standalone == nil else { return false }
                      if let index = candidate.activity?.events.firstIndex(where: { $0.id == event.id }) {
                          candidate.activity?.events[index].moment = retained.moment
                      } else if var timeline = candidate.training {
                          var review = timeline.resolvedReview
                          review.event?.moment = retained.moment
                          timeline.updateReview(review)
                          candidate.training = timeline
                      }
                      return true
                  }), candidate.activity?.validation == nil,
                  references.allSatisfy({ id in
                      guard let item = backupItems[id] else { return false }
                      return localItems[id].map { $0 == item } ?? true
                  }) else {
                conflicts += 1
                continue
            }
            needed.formUnion(references)
            selected.append(candidate)
            if !overlaps.isEmpty { reconnected[entry.id] = Set(overlaps.map(\.id)) }
        }
        return RestorePreview(selected: selected, identical: identical, conflicts: conflicts,
                              items: needed.compactMap { localItems[$0] == nil ? backupItems[$0] : nil },
                              reconnected: reconnected)
    }

    func restore(_ backup: Backup, selected ids: Set<UUID>, session: Session,
                 applicationPassword: String, includeSettings: Bool = false) throws -> Session {
        let verified = try unlock(password: applicationPassword)
        guard verified.key == session.key, verified.snapshot == session.snapshot,
              verified.snapshot.privateDraft == nil, verified.snapshot.trainingDraft == nil else {
            throw Failure.staleSession
        }
        var updated = verified.snapshot
        let preview = previewRestore(backup, into: updated)
        guard ids.isSubset(of: Set(preview.selected.map(\.id))) else { throw Failure.staleSession }
        if includeSettings {
            guard updated.entries.isEmpty, (updated.items ?? []).isEmpty,
                  preview.conflicts == 0, ids == Set(backup.library.entries.map(\.id)) else {
                throw Failure.staleSession
            }
            return try save(backup.library, from: verified)
        }
        let selected = preview.selected.filter { ids.contains($0.id) }
        let dependencies = Set(selected.flatMap { entry in
            ([entry] + (entry.revisions ?? [])).flatMap { $0.background.items + ($0.background.tagIDs ?? []) }
        })
        for entry in selected {
            let linked = preview.reconnected[entry.id] ?? []
            updated.entries.removeAll { linked.contains($0.id) && $0.standalone != nil }
            try updated.storeEntry(entry)
        }
        let newItems = preview.items.filter { dependencies.contains($0.id) }
        if !newItems.isEmpty { updated.items = (updated.items ?? []) + newItems }
        return try save(updated, from: verified)
    }

    struct Session: Sendable {
        let key: Data
        let snapshot: LibrarySnapshot
    }

    enum Failure: Error { case alreadyExists, malformed, invalidPassword, staleSession }

    private struct Archive: Codable {
        let version: Int
        let passwordKey: Data
        let recoveryKey: Data
        let snapshot: Data
    }

    private let file: URL

    init(directory: URL = .applicationSupportDirectory.appendingPathComponent("JianXu", isDirectory: true)) {
        file = directory.appendingPathComponent("library.vault")
    }

    func exists() -> Bool { FileManager.default.fileExists(atPath: file.path) }

    static func validPassword(_ password: String) -> Bool {
        (6...128).contains(password.utf8.count)
            && password.unicodeScalars.count >= 6
            && !password.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.utf8.contains(0)
    }

    func create(password: String, recovery: String) throws -> Session {
        guard !exists() else { throw Failure.alreadyExists }
        guard Self.validPassword(password) else { throw Failure.invalidPassword }
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let snapshot = LibrarySnapshot()
        try persist(Archive(version: 1,
                            passwordKey: CredentialCipher.seal(key, password: password),
                            recoveryKey: CredentialCipher.seal(key, password: recovery),
                            snapshot: seal(snapshot, key: key)))
        return Session(key: key, snapshot: snapshot)
    }

    func unlock(password: String) throws -> Session {
        let archive = try read()
        let key = try CredentialCipher.open(Data.self, data: archive.passwordKey, password: password)
        return Session(key: key, snapshot: try open(archive.snapshot, key: key))
    }

    func recover(code: String, newPassword: String, replacement: String) throws -> Session {
        guard Self.validPassword(newPassword) else { throw Failure.invalidPassword }
        let archive = try read()
        let key = try CredentialCipher.open(Data.self, data: archive.recoveryKey, password: code)
        let snapshot = try open(archive.snapshot, key: key)
        try persist(Archive(version: 1,
                            passwordKey: CredentialCipher.seal(key, password: newPassword),
                            recoveryKey: CredentialCipher.seal(key, password: replacement),
                            snapshot: archive.snapshot))
        return Session(key: key, snapshot: snapshot)
    }

    func save(_ snapshot: LibrarySnapshot, from session: Session) throws -> Session {
        let archive = try read()
        guard try open(archive.snapshot, key: session.key) == session.snapshot else {
            throw Failure.staleSession
        }
        try persist(Archive(version: archive.version, passwordKey: archive.passwordKey,
                            recoveryKey: archive.recoveryKey,
                            snapshot: seal(snapshot, key: session.key)))
        return Session(key: session.key, snapshot: snapshot)
    }

    func checkpointTraining(_ checkpoint: TrainingCheckpoint, key: Data) throws -> Session {
        try updateTraining(key: key) { snapshot in
            guard snapshot.privateDraft == nil else { throw Failure.staleSession }
            guard !snapshot.entries.contains(where: { $0.id == checkpoint.timeline.id }) else { return }
            guard snapshot.trainingDraft == nil || snapshot.trainingDraft?.timeline.id == checkpoint.timeline.id else {
                throw Failure.staleSession
            }
            snapshot.trainingDraft = checkpoint
        }
    }

    func completeTraining(_ timeline: TrainingTimeline, save: Bool, key: Data,
                          keepEvent: Bool = false) throws -> Session {
        try updateTraining(key: key) { snapshot in
            guard snapshot.privateDraft == nil else { throw Failure.staleSession }
            guard snapshot.trainingDraft == nil || snapshot.trainingDraft?.timeline.id == timeline.id else {
                throw Failure.staleSession
            }
            if save {
                guard timeline.phase == .finished else { throw Failure.malformed }
                if !snapshot.entries.contains(where: { $0.id == timeline.id }) {
                    try snapshot.storeEntry(.init(training: timeline))
                }
            } else if keepEvent, let event = timeline.resolvedReview.event {
                try snapshot.storeEntry(.init(event: event))
            }
            snapshot.trainingDraft = nil
        }
    }

    func applyJournal(_ change: JournalChange, key: Data) throws -> Session {
        try updateTraining(key: key) { snapshot in
            try snapshot.apply(change)
        }
    }

    private func updateTraining(key: Data, change: (inout LibrarySnapshot) throws -> Void) throws -> Session {
        let archive = try read()
        let old = try open(archive.snapshot, key: key)
        var updated = old
        try change(&updated)
        if updated != old {
            try persist(Archive(version: archive.version, passwordKey: archive.passwordKey,
                                recoveryKey: archive.recoveryKey,
                                snapshot: seal(updated, key: key)))
        }
        return Session(key: key, snapshot: updated)
    }

    private func read() throws -> Archive {
        let archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: file))
        guard archive.version == 1 else { throw Failure.malformed }
        return archive
    }

    private func persist(_ archive: Archive) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtection]
        #else
        let options: Data.WritingOptions = .atomic
        #endif
        try JSONEncoder().encode(archive).write(to: file, options: options)
    }

    private func seal(_ snapshot: LibrarySnapshot, key: Data) throws -> Data {
        guard key.count == 32,
              let combined = try AES.GCM.seal(JSONEncoder().encode(snapshot),
                                              using: SymmetricKey(data: key)).combined else {
            throw Failure.malformed
        }
        return combined
    }

    private func open(_ sealed: Data, key: Data) throws -> LibrarySnapshot {
        guard key.count == 32 else { throw Failure.malformed }
        let bytes = try AES.GCM.open(AES.GCM.SealedBox(combined: sealed), using: SymmetricKey(data: key))
        return try JSONDecoder().decode(LibrarySnapshot.self, from: bytes)
    }
}

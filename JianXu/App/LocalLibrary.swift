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

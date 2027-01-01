import Foundation

enum JournalChange: Sendable {
    case checkpoint(PrivateActivity)
    case leave(UUID, Date)
    case discard(PrivateActivity, keepEvents: Bool)
    case save(LibrarySnapshot.Entry, editing: Bool)
    case remove(UUID, keepEvents: Bool)
    case item(JournalItem)
    case erase(UUID)
}

enum ActivityKind: String, Codable, CaseIterable, Hashable, Sendable {
    case solo = "个人活动"
    case partner = "双人活动"
}

enum EventAnswer: String, Codable, CaseIterable, Sendable {
    case unknown = "未记录"
    case none = "未发生"
    case occurred = "已发生"
}

// A calendar day has no implicit clock time. Only a user-supplied or recorded
// instant can participate in an elapsed-time calculation.
struct JournalMoment: Codable, Equatable, Sendable {
    enum Precision: String, Codable, CaseIterable, Sendable {
        case day = "仅日期"
        case stage = "仅阶段"
        case estimate = "大约时间"
        case exact = "准确时间"
    }

    private(set) var day: DateComponents
    private(set) var instant: Date?
    private(set) var precision: Precision

    init(_ date: Date, _ precision: Precision = .exact) {
        day = Calendar.current.dateComponents([.year, .month, .day], from: date)
        instant = precision == .day || precision == .stage ? nil : date
        self.precision = precision
    }

    var calendarDate: Date { instant ?? Calendar.current.date(from: day) ?? .distantPast }
    var label: String {
        let date = calendarDate.formatted(date: .numeric, time: .omitted)
        guard let instant else {
            return date + (precision == .stage ? " · 仅阶段" : " · 具体时间未知")
        }
        return date + (precision == .estimate ? " · 约 " : " · ") +
            instant.formatted(date: .omitted, time: .standard)
    }
}

struct PersonalEvent: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var moment: JournalMoment
    var source: String
    var markedAt: Date?
    var round: Int?
    var stage: String?

    var detached: Self {
        Self(id: id, moment: moment, source: source)
    }
}

struct JournalItem: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var category = ""
    var note = ""
    var created = Date()
    var archived = false
    var tag: Bool?

    var isTag: Bool { tag == true }
}

struct ActivityBackground: Codable, Equatable, Sendable {
    var lubricant = ""
    var external = ""
    var posture = ""
    var environment = ""
    var items: [UUID] = []
    var tagIDs: [UUID]?
    var tags = ""
    var note = ""

    mutating func removeReference(_ id: UUID) {
        items.removeAll { $0 == id }
        tagIDs?.removeAll { $0 == id }
    }

    func tagNames(in catalog: [JournalItem]) -> String {
        let names = catalog.filter { $0.isTag && tagIDs?.contains($0.id) == true }.map(\.name)
        return ([tags] + names).filter { !$0.isEmpty }.joined(separator: "、")
    }
}

struct PrivateActivity: Codable, Equatable, Identifiable, Sendable {
    struct Pause: Codable, Equatable, Sendable {
        let start: Date
        var end: Date?
    }

    var id = UUID()
    var kind: ActivityKind
    var start: JournalMoment
    var live: Bool
    var end: Date?
    var pauses: [Pause] = []
    var splits: [Date] = []
    var away: [Pause] = []
    var background = ActivityBackground()
    var answer: EventAnswer = .unknown
    var events: [PersonalEvent] = []

    init(kind: ActivityKind, live: Bool, at date: Date = Date()) {
        self.kind = kind
        self.live = live
        start = JournalMoment(date, live ? .exact : .day)
        if !live { setAnswer(.occurred) }
    }

    var paused: Bool { pauses.last.map { $0.end == nil } ?? false }
    var running: Bool { live && end == nil }
    var title: String { kind.rawValue }

    mutating func setAnswer(_ value: EventAnswer) {
        answer = value
        if value == .occurred {
            if events.isEmpty { appendEvent(at: live ? JournalMoment(end ?? Date()) : start) }
        } else {
            events.removeAll()
        }
    }

    mutating func appendEvent(at moment: JournalMoment, marked: Bool = false) {
        answer = .occurred
        events.append(PersonalEvent(moment: moment, source: kind.rawValue,
                                    markedAt: marked ? moment.instant : nil,
                                    round: splits.isEmpty ? nil : splits.count + 1))
    }

    mutating func changeStart(to next: JournalMoment) {
        let old = start
        start = next
        for index in events.indices where events[index].moment == old && events[index].markedAt == nil {
            events[index].moment = next
        }
    }

    mutating func togglePause(at date: Date) {
        guard running else { return }
        if paused { pauses[pauses.count - 1].end = date }
        else { pauses.append(Pause(start: date)) }
    }

    mutating func leave(at date: Date) {
        guard running, away.isEmpty || away.last?.end != nil else { return }
        away.append(Pause(start: date))
    }

    mutating func returnAt(_ date: Date) {
        if !away.isEmpty && away.last?.end == nil { away[away.count - 1].end = date }
    }

    mutating func finish(at date: Date) {
        if paused { togglePause(at: date) }
        trimAway(at: date)
        end = date
    }

    private mutating func trimAway(at date: Date) {
        away.removeAll { $0.start >= date }
        for index in away.indices where (away[index].end ?? .distantFuture) > date {
            away[index].end = date
        }
    }

    mutating func updateFinish(_ date: Date) {
        guard let old = end else { return }
        if pauses.last?.end == old { pauses[pauses.count - 1].end = date }
        trimAway(at: date)
        end = date
    }

    func elapsed(at date: Date) -> Double? {
        guard live, let origin = start.instant else { return nil }
        let limit = min(date, end ?? date)
        let excluded = pauses.reduce(0.0) { total, pause in
            total + max(0, min(limit, pause.end ?? limit).timeIntervalSince(pause.start))
        }
        return max(0, limit.timeIntervalSince(origin) - excluded)
    }

    var validation: String? {
        if start.calendarDate == .distantPast { return "日期无效。" }
        if start.calendarDate > Date() { return "开始日期不能在未来。" }
        if live {
            guard let origin = start.instant, let end, end >= origin, end <= Date() else {
                return "请核对开始与结束时刻。"
            }
            var boundary = origin
            for pause in pauses {
                guard let resumed = pause.end, pause.start >= boundary, resumed >= pause.start, resumed <= end else {
                    return "暂停区间超出活动范围，请核对结束时间。"
                }
                boundary = resumed
            }
            if splits.contains(where: { $0 < origin || $0 > end }) { return "分轮超出活动范围。" }
        }
        if (answer == .occurred) != !events.isEmpty { return "请核对事件数量。" }
        for event in events {
            let date = event.moment.calendarDate
            let calendar = Calendar.current
            if date > Date() || calendar.compare(date, to: start.calendarDate, toGranularity: .day) == .orderedAscending {
                return "请核对事件日期。"
            }
            if let time = event.moment.instant, let origin = start.instant, time < origin {
                return "事件早于开始时间。"
            }
            if let end, date > end { return "事件晚于结束时间。" }
        }
        return nil
    }
}

struct TrainingReview: Codable, Equatable, Sendable {
    var answer: EventAnswer = .unknown
    var event: PersonalEvent?
    var reason = ""
    var intention = ""
    var timing = ""
    var awareness = ""
    var attempt = ""
    var margin = ""
    var background = ActivityBackground()
    var recalled: [Int] = []
}

extension LibrarySnapshot.Entry {
    init(activity: PrivateActivity) {
        self.init(id: activity.id, date: activity.start.calendarDate, title: activity.title, activity: activity)
    }

    init(event: PersonalEvent) {
        self.init(id: event.id, date: event.moment.calendarDate, title: "独立事件", standalone: event.detached)
    }

    init(training: TrainingTimeline) {
        self.init(id: training.id, date: training.started, title: "个人训练", training: training)
    }

    var moment: JournalMoment { activity?.start ?? standalone?.moment ?? JournalMoment(date) }
    var background: ActivityBackground {
        var info = activity?.background ?? training?.review?.background ?? ActivityBackground()
        if info.lubricant.isEmpty {
            if training?.condition == .plain { info.lubricant = "无" }
            if training?.condition == .lubricant { info.lubricant = "有" }
        }
        return info
    }
    var events: [PersonalEvent] {
        if let standalone { return [standalone] }
        if let activity { return activity.events }
        if let event = training?.resolvedReview.event { return [event] }
        return []
    }
    var answer: EventAnswer {
        activity?.answer ?? training?.resolvedReview.answer ?? (standalone == nil ? .unknown : .occurred)
    }

    var comparable: Bool {
        guard let training, training.condition?.comparable == true,
              let first = training.rounds.first else { return false }
        return first.adjustment != nil && !first.interrupted && training.changedFromRound != 0
    }

    var week: String {
        var calendar = Calendar.current
        calendar.firstWeekday = 2
        return calendar.dateInterval(of: .weekOfYear, for: date)?.start.formatted(date: .numeric, time: .omitted) ?? "未知"
    }

    mutating func scrubItem(_ id: UUID) {
        activity?.background.removeReference(id)
        training?.review?.background.removeReference(id)
        if let revisions {
            self.revisions = revisions.map { old in
                var copy = old
                copy.scrubItem(id)
                return copy
            }
        }
    }
}

extension LibrarySnapshot {
    mutating func apply(_ change: JournalChange) throws {
        switch change {
        case .checkpoint(let draft):
            guard trainingDraft == nil, privateDraft == nil || privateDraft?.id == draft.id,
                  !entries.contains(where: { $0.id == draft.id }), draft.live else {
                throw LocalLibrary.Failure.staleSession
            }
            privateDraft = draft
        case .leave(let id, let date):
            if privateDraft?.id == id { privateDraft?.leave(at: date) }
        case .discard(let draft, let keep):
            guard privateDraft?.id == draft.id else { throw LocalLibrary.Failure.staleSession }
            if keep {
                for event in draft.events { try storeEntry(Entry(event: event)) }
            }
            privateDraft = nil
        case .save(let entry, let editing):
            if entry.activity?.live == true && !editing {
                guard privateDraft?.id == entry.id || entries.contains(where: { $0.id == entry.id }) else {
                    throw LocalLibrary.Failure.staleSession
                }
            }
            try storeEntry(entry, editing: editing)
            if privateDraft?.id == entry.id { privateDraft = nil }
        case .remove(let id, let keep):
            try removeEntry(id, keepEvents: keep)
        case .item(let item):
            var list = items ?? []
            if item.isTag {
                let value = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !value.isEmpty, !list.contains(where: {
                    $0.id != item.id && $0.isTag && $0.name.localizedCaseInsensitiveCompare(value) == .orderedSame
                }) else { throw LocalLibrary.Failure.malformed }
            }
            list.removeAll { $0.id == item.id }
            list.append(item)
            items = list
        case .erase(let id):
            eraseItem(id)
        }
    }

    var timeline: [PersonalEvent] {
        entries.flatMap(\.events).sorted { $0.moment.calendarDate > $1.moment.calendarDate }
    }

    func interval(before date: Date, excluding id: UUID? = nil) -> String {
        let sessions = entries.filter { $0.id != id }
        let earlier = sessions.flatMap(\.events).filter { $0.moment.calendarDate < date }
        guard let latest = earlier.max(by: { $0.moment.calendarDate < $1.moment.calendarDate }) else {
            return "暂无已记录事件"
        }
        let moment = latest.moment
        let uncertain = earlier.contains {
            $0.moment.precision != .exact && Calendar.current.isDate($0.moment.calendarDate, inSameDayAs: moment.calendarDate)
        } || sessions.contains {
            $0.answer == .unknown && $0.moment.precision != .exact &&
                Calendar.current.isDate($0.date, inSameDayAs: moment.calendarDate)
        }
        let label: String
        if uncertain || moment.precision != .exact {
            label = "最近记录 " + moment.calendarDate.formatted(date: .numeric, time: .omitted) + " · 间隔不确定"
        } else {
            let minutes = Int(date.timeIntervalSince(moment.calendarDate) / 60)
            label = "距上次已记录事件 \(minutes / 1440) 天 \(minutes / 60 % 24) 小时 \(minutes % 60) 分"
        }
        let unknown = sessions.filter {
            $0.answer == .unknown && $0.date > moment.calendarDate && $0.date < date
        }.count
        return unknown == 0 ? label : label + " · 之后有 \(unknown) 次活动未确认"
    }

    mutating func storeEntry(_ entry: Entry, editing: Bool = false) throws {
        guard entry.activity?.validation == nil else { throw LocalLibrary.Failure.malformed }
        let ids = Set(entry.events.map(\.id))
        guard ids.count == entry.events.count,
              !entries.contains(where: { row in
                  row.id != entry.id && row.events.contains { ids.contains($0.id) }
              }) else { throw LocalLibrary.Failure.staleSession }
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            guard editing else {
                guard entries[index] == entry else { throw LocalLibrary.Failure.staleSession }
                return
            }
            var original = entries[index]
            guard original.editedAt == entry.editedAt else { throw LocalLibrary.Failure.staleSession }
            var next = entry
            let previous = original.revisions ?? []
            original.revisions = nil
            next.revisions = previous + [original]
            next.editedAt = Date()
            entries[index] = next
        } else {
            guard !editing else { throw LocalLibrary.Failure.staleSession }
            entries.insert(entry, at: 0)
        }
    }

    mutating func removeEntry(_ id: UUID, keepEvents: Bool) throws {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        let row = entries.remove(at: index)
        if keepEvents && row.standalone == nil {
            for event in row.events { try storeEntry(Entry(event: event)) }
        }
    }

    mutating func eraseItem(_ id: UUID) {
        items?.removeAll { $0.id == id }
        for index in entries.indices { entries[index].scrubItem(id) }
        privateDraft?.background.removeReference(id)
        trainingDraft?.timeline.review?.background.removeReference(id)
    }
}

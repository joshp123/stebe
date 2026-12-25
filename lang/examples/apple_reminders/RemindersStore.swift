import Foundation
import Observation

// Live and deterministic service implementations wired via `provide live` / `provide preview`.

public struct LiveClock: Clock {
    public init() {}

    public func nowIso() -> String {
        Date.now.ISO8601Format()
    }
}

public struct FixedClock: Clock {
    public let iso: String

    public init(_ iso: String) {
        self.iso = iso
    }

    public func nowIso() -> String {
        iso
    }
}

public struct FilePersistence: Persistence {
    public let url: URL?

    public init(url: URL? = FilePersistence.defaultPersistenceURL()) {
        self.url = url
    }

    public static func defaultPersistenceURL() -> URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        let bundleId = Bundle.main.bundleIdentifier ?? "dev.stebe.sample.AppleReminders"
        return base.appendingPathComponent(bundleId, isDirectory: true).appendingPathComponent("reminders.json")
    }

    public func loadCatalog() throws -> RemindersCatalog? {
        guard let url, FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(RemindersCatalog.self, from: data)
    }

    public func saveCatalog(catalog: RemindersCatalog) throws {
        guard let url else { return }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let data = try JSONEncoder().encode(catalog)
        try data.write(to: url, options: .atomic)
    }
}

public struct InMemoryPersistence: Persistence {
    public init() {}

    public func loadCatalog() throws -> RemindersCatalog? {
        nil
    }

    public func saveCatalog(catalog: RemindersCatalog) throws {}
}

// Pure-Foundation helpers on Protobuf types (zero SwiftUI imports).

private enum ReminderDateCodec {
    static var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return cal
    }

    static func parse(_ iso: String) -> Date? {
        guard !iso.isEmpty else { return nil }
        return try? Date(iso, strategy: .iso8601)
    }

    static func format(_ date: Date) -> String {
        date.ISO8601Format()
    }

    static func formatShort(_ date: Date, relativeTo now: Date) -> String {
        let cal = Calendar.current
        let timeFormatter = DateFormatter()
        timeFormatter.calendar = cal
        timeFormatter.timeZone = cal.timeZone
        timeFormatter.locale = Locale(identifier: "en_GB")
        timeFormatter.dateFormat = "HH:mm"
        let timeStr = timeFormatter.string(from: date)

        if cal.isDate(date, inSameDayAs: now) {
            return "Today, \(timeStr)"
        }
        if let yesterday = cal.date(byAdding: .day, value: -1, to: now),
           cal.isDate(date, inSameDayAs: yesterday)
        {
            return "Yesterday, \(timeStr)"
        }
        if let tomorrow = cal.date(byAdding: .day, value: 1, to: now),
           cal.isDate(date, inSameDayAs: tomorrow)
        {
            return "Tomorrow, \(timeStr)"
        }
        let dayFormatter = DateFormatter()
        dayFormatter.calendar = cal
        dayFormatter.timeZone = cal.timeZone
        dayFormatter.locale = Locale(identifier: "en_GB")
        dayFormatter.dateFormat = "d MMM, HH:mm"
        return dayFormatter.string(from: date)
    }
}

public extension ReminderListIcon {
    static var selectableCases: [ReminderListIcon] {
        [.listBullet, .cart, .briefcase, .airplane, .house, .heart, .star, .book, .wrench]
    }

    var symbolName: String {
        switch self {
        case .unspecified, .listBullet: return "list.bullet"
        case .cart: return "cart.fill"
        case .briefcase: return "briefcase.fill"
        case .airplane: return "airplane"
        case .house: return "house.fill"
        case .heart: return "heart.fill"
        case .star: return "star.fill"
        case .book: return "book.fill"
        case .wrench: return "wrench.and.screwdriver.fill"
        }
    }

    var displayName: LocalizedStringResource {
        switch self {
        case .unspecified, .listBullet: return "List"
        case .cart: return "Shopping"
        case .briefcase: return "Work"
        case .airplane: return "Travel"
        case .house: return "Home"
        case .heart: return "Health"
        case .star: return "Starred"
        case .book: return "Reading"
        case .wrench: return "Projects"
        }
    }
}

public extension ReminderPriority {
    static var selectableCases: [ReminderPriority] {
        [.none, .low, .medium, .high]
    }

    var displayName: LocalizedStringResource {
        switch self {
        case .unspecified, .none: return "None"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        }
    }

    var exclamations: String {
        switch self {
        case .unspecified, .none: return ""
        case .low: return "!"
        case .medium: return "!!"
        case .high: return "!!!"
        }
    }

    var hasPriority: Bool {
        switch self {
        case .unspecified, .none: return false
        case .low, .medium, .high: return true
        }
    }
}

public extension ReminderRepeatRule {
    static var selectableCases: [ReminderRepeatRule] {
        [.never, .daily, .weekly, .monthly]
    }

    var displayName: LocalizedStringResource {
        switch self {
        case .unspecified, .never: return "Never"
        case .daily: return "Daily"
        case .weekly: return "Weekly"
        case .monthly: return "Monthly"
        }
    }

    var shortLabel: String {
        switch self {
        case .unspecified, .never: return ""
        case .daily: return "Daily"
        case .weekly: return "Weekly"
        case .monthly: return "Monthly"
        }
    }

    var hasRepeat: Bool {
        switch self {
        case .unspecified, .never: return false
        case .daily, .weekly, .monthly: return true
        }
    }
}

public extension Reminder {
    nonisolated(unsafe) static var defaultReferenceDate: Date = Date(timeIntervalSince1970: 0)

    var hasDueDate: Bool {
        get { !dueDateIso.isEmpty }
        set {
            if newValue {
                if dueDateIso.isEmpty {
                    let cal = ReminderDateCodec.utcCalendar
                    let base = Self.defaultReferenceDate
                    let defaultTime = cal.date(bySettingHour: 9, minute: 0, second: 0, of: base) ?? base
                    dueDateIso = ReminderDateCodec.format(defaultTime)
                }
            } else {
                dueDateIso = ""
            }
        }
    }

    var dueDateValue: Date {
        get { ReminderDateCodec.parse(dueDateIso) ?? Self.defaultReferenceDate }
        set { dueDateIso = ReminderDateCodec.format(newValue) }
    }

    var hasNotes: Bool {
        !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasLocation: Bool {
        !locationNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "New Reminder" : trimmed
    }

    var titledWithPriority: String {
        priority.hasPriority ? "\(priority.exclamations) \(displayTitle)" : displayTitle
    }
}

public extension ReminderList {
    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Untitled List" : trimmed
    }
}

@Observable
@MainActor
public final class RemindersStore {
    public var lists: [ReminderList]
    public var reminders: [Reminder]
    public var hasLoadError: Bool = false
    public var isEditingLists: Bool = false
    public var loadErrorMessage: String = "The reminders data could not be read because it is not in a valid format."
    public var persistenceErrorMessage: String? = nil

    private let clock: any Clock
    private let persistence: any Persistence

    public init(
        catalog: RemindersCatalog = StebeSample_defaultReminders.value,
        clock: any Clock,
        persistence: any Persistence
    ) {
        self.clock = clock
        self.persistence = persistence
        if let now = ReminderDateCodec.parse(clock.nowIso()) {
            Reminder.defaultReferenceDate = now
        }
        do {
            if let loaded = try persistence.loadCatalog() {
                self.lists = loaded.lists
                self.reminders = loaded.reminders
            } else {
                self.lists = catalog.lists
                self.reminders = catalog.reminders
            }
        } catch {
            // Never silently overwrite unreadable user data with sample records.
            self.lists = []
            self.reminders = []
            self.hasLoadError = true
            self.loadErrorMessage = "Saved reminders could not be read: \(error.localizedDescription)"
        }
    }

    private var nowDate: Date {
        ReminderDateCodec.parse(clock.nowIso()) ?? Date.now
    }

    private var endOfTodayUtc: Date {
        let cal = ReminderDateCodec.utcCalendar
        let startOfDay = cal.startOfDay(for: nowDate)
        return cal.date(byAdding: DateComponents(day: 1, second: -1), to: startOfDay) ?? nowDate
    }

    @discardableResult
    private func persistIfConfigured() -> Bool {
        do {
            let catalog = RemindersCatalog(lists: lists, reminders: reminders)
            try persistence.saveCatalog(catalog: catalog)
            persistenceErrorMessage = nil
            return true
        } catch {
            persistenceErrorMessage = "Could not save reminders: \(error.localizedDescription)"
            return false
        }
    }

    public func reloadReminders() async throws {
        do {
            if let loaded = try persistence.loadCatalog() {
                lists = loaded.lists
                reminders = loaded.reminders
            }
            hasLoadError = false
        } catch {
            hasLoadError = true
            loadErrorMessage = "Saved reminders could not be read: \(error.localizedDescription)"
            throw error
        }
    }

    public func loadSampleData() {
        let sample = StebeSample_defaultReminders.value
        lists = sample.lists
        reminders = sample.reminders
        hasLoadError = false
        _ = persistIfConfigured()
    }

    // MARK: - Fine-Grained Queries

    private func sortActive(_ items: [Reminder]) -> [Reminder] {
        items.sorted { lhs, rhs in
            let ld = ReminderDateCodec.parse(lhs.dueDateIso)
            let rd = ReminderDateCodec.parse(rhs.dueDateIso)
            switch (ld, rd) {
            case let (a?, b?) where a != b:
                return a < b
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
        }
    }

    public var todayReminders: [Reminder] {
        let cutoff = endOfTodayUtc
        let matches = reminders.filter { rem in
            guard !rem.isCompleted, let due = ReminderDateCodec.parse(rem.dueDateIso) else {
                return false
            }
            return due <= cutoff
        }
        return sortActive(matches)
    }

    public var scheduledReminders: [Reminder] {
        let matches = reminders.filter { !$0.isCompleted && ReminderDateCodec.parse($0.dueDateIso) != nil }
        return sortActive(matches)
    }

    public var allActiveReminders: [Reminder] {
        sortActive(reminders.filter { !$0.isCompleted })
    }

    public var flaggedReminders: [Reminder] {
        sortActive(reminders.filter { !$0.isCompleted && $0.isFlagged })
    }

    public var completedReminders: [Reminder] {
        reminders
            .filter { $0.isCompleted }
            .sorted { lhs, rhs in
                if lhs.completedAtIso != rhs.completedAtIso {
                    return lhs.completedAtIso > rhs.completedAtIso
                }
                return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
            }
    }

    public func reminders(in listId: String) -> [Reminder] {
        sortActive(reminders.filter { !$0.isCompleted && $0.listId == listId })
    }

    public var activeLists: [ReminderList] {
        lists.filter { countForList(id: $0.id) > 0 }
    }

    public func countForList(id: String) -> Int {
        reminders.reduce(into: 0) { count, rem in
            if !rem.isCompleted && rem.listId == id {
                count += 1
            }
        }
    }

    public func countTextForList(id: String) -> String {
        String(countForList(id: id))
    }

    public var todayCount: Int { todayReminders.count }
    public var scheduledCount: Int { scheduledReminders.count }
    public var allCount: Int { allActiveReminders.count }
    public var flaggedCount: Int { flaggedReminders.count }
    public var completedCount: Int { completedReminders.count }

    public var todayCountText: String { String(todayCount) }
    public var scheduledCountText: String { String(scheduledCount) }
    public var allCountText: String { String(allCount) }
    public var flaggedCountText: String { String(flaggedCount) }
    public var completedCountText: String { String(completedCount) }
    public var hasCompletedReminders: Bool { completedCount > 0 }

    public var todaySymbolName: String {
        let day = ReminderDateCodec.utcCalendar.component(.day, from: nowDate)
        return (1...31).contains(day) ? "\(day).calendar" : "calendar"
    }

    public func toggleEditingLists() {
        isEditingLists.toggle()
    }

    public func searchResults(query: String) -> [Reminder] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let matched = reminders.filter { rem in
            rem.title.localizedCaseInsensitiveContains(trimmed)
                || rem.notes.localizedCaseInsensitiveContains(trimmed)
                || rem.locationNote.localizedCaseInsensitiveContains(trimmed)
                || listName(for: rem).localizedCaseInsensitiveContains(trimmed)
        }
        return matched.sorted { lhs, rhs in
            if lhs.isCompleted != rhs.isCompleted {
                return !lhs.isCompleted
            }
            return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    public func reminder(id: String) -> Reminder? {
        reminders.first(where: { $0.id == id })
    }

    public func list(id: String) -> ReminderList? {
        lists.first(where: { $0.id == id })
    }

    public func listName(for reminder: Reminder) -> String {
        list(id: reminder.listId)?.displayName ?? "Reminders"
    }

    public func isOverdue(_ reminder: Reminder) -> Bool {
        guard !reminder.isCompleted, let due = ReminderDateCodec.parse(reminder.dueDateIso) else {
            return false
        }
        return due < nowDate
    }

    public func formattedDueDate(_ reminder: Reminder) -> String {
        if reminder.isCompleted {
            if let completedAt = ReminderDateCodec.parse(reminder.completedAtIso) {
                return "Completed \(ReminderDateCodec.formatShort(completedAt, relativeTo: nowDate))"
            }
            return ""
        }
        guard let due = ReminderDateCodec.parse(reminder.dueDateIso) else { return "" }
        return ReminderDateCodec.formatShort(due, relativeTo: nowDate)
    }

    public func secondaryTags(for reminder: Reminder) -> String {
        var parts: [String] = []
        if reminder.repeatRule.hasRepeat {
            parts.append(reminder.repeatRule.shortLabel)
        }
        if reminder.hasLocation {
            parts.append(reminder.locationNote.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return parts.joined(separator: " · ")
    }

    public var defaultListId: String {
        lists.first?.id ?? "reminders"
    }

    public var sampleListId: String {
        guard let preferred = lists.first(where: { $0.id == "groceries" }) ?? lists.first else {
            preconditionFailure("RemindersStore requires canonical lists from default_reminders.textproto")
        }
        return preferred.id
    }

    public var sampleReminder: Reminder {
        guard let first = reminders.first(where: { !$0.isCompleted }) ?? reminders.first else {
            preconditionFailure("RemindersStore requires canonical reminders from default_reminders.textproto")
        }
        return first
    }

    public var sampleReminderId: String {
        sampleReminder.id
    }

    // MARK: - Draft Constructors & Mutations

    public func beginNewReminder(listId: String) -> Reminder {
        let resolvedListId = list(id: listId)?.id ?? defaultListId
        return Reminder(
            id: UUID().uuidString,
            listId: resolvedListId,
            title: "",
            notes: "",
            dueDateIso: "",
            isCompleted: false,
            completedAtIso: "",
            isFlagged: false,
            priority: .none,
            repeatRule: .never,
            locationNote: ""
        )
    }

    public func prepareEditDraft(_ reminder: Reminder) -> Reminder {
        reminder
    }

    public func beginNewList() -> ReminderList {
        ReminderList(
            id: UUID().uuidString,
            name: "",
            color: .blue,
            icon: .listBullet
        )
    }

    public func createReminder(_ draft: Reminder) {
        let trimmed = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !reminders.contains(where: { $0.id == draft.id }) else { return }
        var normalized = draft
        normalized.title = trimmed
        if list(id: normalized.listId) == nil {
            normalized.listId = defaultListId
        }
        reminders.append(normalized)
        persistIfConfigured()
    }

    @discardableResult
    public func commitExistingReminder(_ edited: Reminder) -> Bool {
        guard let idx = reminders.firstIndex(where: { $0.id == edited.id }) else {
            return false
        }
        var normalized = edited
        let trimmed = normalized.title.trimmingCharacters(in: .whitespacesAndNewlines)
        normalized.title = trimmed.isEmpty ? reminders[idx].title : trimmed
        if list(id: normalized.listId) == nil {
            normalized.listId = defaultListId
        }
        reminders[idx] = normalized
        persistIfConfigured()
        return true
    }

    public func updateReminder(_ edited: Reminder) {
        _ = commitExistingReminder(edited)
    }

    public func toggleComplete(id: String) {
        guard let idx = reminders.firstIndex(where: { $0.id == id }) else { return }
        reminders[idx].isCompleted.toggle()
        if reminders[idx].isCompleted {
            reminders[idx].completedAtIso = clock.nowIso()
        } else {
            reminders[idx].completedAtIso = ""
        }
        persistIfConfigured()
    }

    public func toggleFlag(id: String) {
        guard let idx = reminders.firstIndex(where: { $0.id == id }) else { return }
        reminders[idx].isFlagged.toggle()
        persistIfConfigured()
    }

    public func deleteReminder(id: String) {
        reminders.removeAll { $0.id == id }
        persistIfConfigured()
    }

    public func createList(_ draft: ReminderList) {
        let trimmed = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard !lists.contains(where: { $0.id == draft.id }) else { return }
        var normalized = draft
        normalized.name = trimmed
        if normalized.color == .unspecified { normalized.color = .blue }
        if normalized.icon == .unspecified { normalized.icon = .listBullet }
        lists.append(normalized)
        persistIfConfigured()
    }

    public func deleteList(id: String) {
        lists.removeAll { $0.id == id }
        reminders.removeAll { $0.listId == id }
        persistIfConfigured()
    }

    public func clearCompleted() {
        reminders.removeAll { $0.isCompleted }
        persistIfConfigured()
    }
}

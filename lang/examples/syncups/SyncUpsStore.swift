import Foundation
import Observation

// Deterministic preview/in-memory service implementations. Live OS adapters live in Adapters/LiveAdapters.swift.

public struct FixedClock: Clock {
    public let iso: String

    public init(_ iso: String) {
        self.iso = iso
    }

    public func nowIso() -> String {
        iso
    }
}

public struct InMemoryPersistence: Persistence {
    public init() {}

    public func loadSyncUps() throws -> [SyncUp]? {
        nil
    }

    public func saveSyncUps(items: [SyncUp]) throws {}
}

public struct PreviewSystemSettings: SystemSettings {
    public init() {}

    public func openAppSettings() {}
}

// App-specific domain projections and pure-Foundation draft mutations on Protobuf types.
public extension SyncUp {
    var duration: Duration {
        Duration.seconds(Int(max(durationMinutes, 1)) * 60)
    }

    var attendeeCount: Int {
        attendees.count
    }

    var displayTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Untitled" : title
    }

    func sheetTitle(isNew: Bool, newTitle: LocalizedStringResource) -> LocalizedStringResource {
        isNew ? newTitle : LocalizedStringResource(stringLiteral: displayTitle)
    }

    private func nextAttendeeId() -> String {
        let existing = Set(attendees.map(\.id))
        var n = attendees.count + 1
        while existing.contains("\(id)-att-\(n)") { n += 1 }
        return "\(id)-att-\(n)"
    }

    mutating func deleteAttendees(_ offsets: IndexSet) {
        for index in offsets.sorted(by: >) {
            if attendees.indices.contains(index) {
                attendees.remove(at: index)
            }
        }
        if attendees.isEmpty {
            attendees.append(Attendee(id: nextAttendeeId(), name: ""))
        }
    }

    mutating func appendEmptyAttendee() {
        attendees.append(Attendee(id: nextAttendeeId(), name: ""))
    }
}

public extension Meeting {
    var date: Date {
        (try? Date(dateIso, strategy: .iso8601)) ?? Date(timeIntervalSince1970: 0)
    }
}

@Observable
@MainActor
public final class SyncUpsStore {
    public var syncUps: [SyncUp]
    public var hasLoadError: Bool = false
    public var loadErrorMessage: String = "The data couldn't be read because it isn't in the correct format."
    public var persistenceErrorMessage: String? = nil
    public var speakerIndexBySyncUpId: [String: Int] = [:]
    public var settingsOpenCount: Int = 0
    private let fallbackCatalog: SyncUpsCatalog
    private let clock: any Clock
    private let persistence: any Persistence
    private let systemSettings: any SystemSettings

    public init(
        catalog: SyncUpsCatalog? = nil,
        clock: any Clock,
        persistence: any Persistence,
        systemSettings: any SystemSettings = PreviewSystemSettings()
    ) {
        let seed = catalog ?? SyncUpsCatalog(syncUps: [])
        self.fallbackCatalog = seed
        self.clock = clock
        self.persistence = persistence
        self.systemSettings = systemSettings
        do {
            if let loaded = try persistence.loadSyncUps() {
                self.syncUps = loaded
            } else {
                self.syncUps = seed.syncUps
            }
        } catch {
            // Never silently replace unreadable saved data with samples.
            self.syncUps = []
            self.hasLoadError = true
            self.loadErrorMessage = "Saved sync-ups could not be read: \(error.localizedDescription)"
        }
    }

    @discardableResult
    private func persistIfConfigured() -> Bool {
        do {
            try persistence.saveSyncUps(items: syncUps)
            persistenceErrorMessage = nil
            return true
        } catch {
            persistenceErrorMessage = "Could not save sync-ups: \(error.localizedDescription)"
            return false
        }
    }

    public func reloadSyncUps() async throws(ReloadSyncUpsError) {
        do {
            if let loaded = try persistence.loadSyncUps() {
                syncUps = loaded
            }
            hasLoadError = false
        } catch {
            hasLoadError = true
            loadErrorMessage = "Saved sync-ups could not be read: \(error.localizedDescription)"
            throw ReloadSyncUpsError.failed
        }
    }

    public func syncUp(id: String) -> SyncUp? {
        syncUps.first(where: { $0.id == id })
    }

    public func meetingRef(syncUpId: String, meetingId: String) -> SyncUpMeetingRef {
        SyncUpMeetingRef(syncUpId: syncUpId, meetingId: meetingId)
    }

    public func meeting(for ref: SyncUpMeetingRef) -> Meeting? {
        syncUp(id: ref.syncUpId)?.meetings.first(where: { $0.id == ref.meetingId })
    }

    private var nextGeneratedId: Int = 1

    private func nextId(_ prefix: String) -> String {
        while true {
            let candidate = "\(prefix)-\(nextGeneratedId)"
            nextGeneratedId += 1
            let exists = syncUps.contains(where: { s in
                s.id == candidate
                    || s.attendees.contains(where: { $0.id == candidate })
                    || s.meetings.contains(where: { $0.id == candidate })
            })
            if !exists { return candidate }
        }
    }

    public func beginNewSyncUp() -> SyncUp {
        let syncId = nextId("syncup")
        return SyncUp(
            id: syncId,
            title: "",
            durationMinutes: 5,
            theme: .bubblegum,
            attendees: [Attendee(id: nextId("att"), name: "")],
            meetings: []
        )
    }

    public func beginEditingSyncUp(id: String) -> SyncUp? {
        guard let target = syncUp(id: id) else { return nil }
        return prepareEditDraft(target)
    }

    public func prepareEditDraft(_ syncUp: SyncUp) -> SyncUp {
        var draft = syncUp
        if draft.attendees.isEmpty {
            draft.attendees = [Attendee(id: nextId("att"), name: "")]
        }
        return draft
    }

    private func normalizedForSave(_ draft: SyncUp) -> SyncUp {
        var cleaned = draft
        cleaned.attendees.removeAll { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if cleaned.attendees.isEmpty {
            cleaned.attendees = [Attendee(id: nextId("att"), name: "")]
        }
        return cleaned
    }

    public func createSyncUp(_ draft: SyncUp) {
        let cleaned = normalizedForSave(draft)
        guard !syncUps.contains(where: { $0.id == cleaned.id }) else { return }
        syncUps.append(cleaned)
        persistIfConfigured()
    }

    public func updateSyncUp(_ edited: SyncUp) {
        _ = commitExistingSyncUp(edited)
    }

    @discardableResult
    public func commitExistingSyncUp(_ edited: SyncUp) -> Bool {
        guard let idx = syncUps.firstIndex(where: { $0.id == edited.id }) else {
            // Do not re-insert a sync-up that vanished while the edit sheet was open.
            return false
        }
        var cleaned = normalizedForSave(edited)
        cleaned.meetings = syncUps[idx].meetings
        syncUps[idx] = cleaned
        persistIfConfigured()
        return true
    }

    public func deleteSyncUp(id: String) {
        syncUps.removeAll { $0.id == id }
        speakerIndexBySyncUpId.removeValue(forKey: id)
        persistIfConfigured()
    }

    public func loadSampleData() {
        syncUps = fallbackCatalog.syncUps
        speakerIndexBySyncUpId = [:]
        hasLoadError = false
        _ = persistIfConfigured()
    }

    public func saveMeeting(for syncUpId: String) {
        guard let idx = syncUps.firstIndex(where: { $0.id == syncUpId }) else { return }
        let m = Meeting(
            id: nextId("meeting"),
            dateIso: clock.nowIso(),
            transcript: "Recorded sync-up for \(syncUps[idx].displayTitle)."
        )
        syncUps[idx].meetings.insert(m, at: 0)
        speakerIndexBySyncUpId[syncUpId] = 0
        persistIfConfigured()
    }

    public func nextSpeaker(_ syncUpId: String) {
        guard let target = syncUp(id: syncUpId) else { return }
        let total = max(target.attendees.count, 1)
        let cur = speakerIndexBySyncUpId[syncUpId] ?? 0
        if cur + 1 < total {
            speakerIndexBySyncUpId[syncUpId] = cur + 1
        }
    }

    public func completedSpeakers(for syncUp: SyncUp) -> Int {
        min((speakerIndexBySyncUpId[syncUp.id] ?? 0) + 1, max(syncUp.attendees.count, 1))
    }

    public func totalSpeakers(for syncUp: SyncUp) -> Int {
        max(syncUp.attendees.count, 1)
    }

    public func currentSpeaker(for syncUp: SyncUp) -> String {
        guard !syncUp.attendees.isEmpty else { return "Someone" }
        let idx = min(speakerIndexBySyncUpId[syncUp.id] ?? 0, syncUp.attendees.count - 1)
        let name = syncUp.attendees[idx].name
        return name.isEmpty ? "Someone" : name
    }

    public func isLastSpeaker(for syncUp: SyncUp) -> Bool {
        let total = max(syncUp.attendees.count, 1)
        return (speakerIndexBySyncUpId[syncUp.id] ?? 0) >= total - 1
    }

    public func speakerProgressText(for syncUp: SyncUp) -> String {
        "Speaker \(completedSpeakers(for: syncUp)) of \(totalSpeakers(for: syncUp))"
    }

    public func recordingProgress(for syncUp: SyncUp) -> Double {
        Double(completedSpeakers(for: syncUp)) / Double(totalSpeakers(for: syncUp))
    }

    public func elapsedDuration(for syncUp: SyncUp) -> Duration {
        let totalSeconds = Int(max(syncUp.durationMinutes, 1)) * 60
        let elapsed = Int(Double(totalSeconds) * recordingProgress(for: syncUp))
        return Duration.seconds(elapsed)
    }

    public func remainingDuration(for syncUp: SyncUp) -> Duration {
        let totalSeconds = Int(max(syncUp.durationMinutes, 1)) * 60
        let elapsed = Int(Double(totalSeconds) * recordingProgress(for: syncUp))
        return Duration.seconds(max(totalSeconds - elapsed, 0))
    }

    public func openSettings() {
        settingsOpenCount += 1
        systemSettings.openAppSettings()
    }
}

#if STEBE_EXPORT_HOST || STEBE_JOURNEY_TEST
public extension SyncUpsStore {
    var sampleSyncUp: SyncUp {
        syncUps.first ?? beginNewSyncUp()
    }

    var sampleSyncUpId: String {
        sampleSyncUp.id
    }

    var sampleMeetingRef: SyncUpMeetingRef {
        let host = syncUps.first(where: { !$0.meetings.isEmpty }) ?? sampleSyncUp
        let meetingId = host.meetings.first?.id ?? "meeting-sample"
        return SyncUpMeetingRef(syncUpId: host.id, meetingId: meetingId)
    }
}
#endif

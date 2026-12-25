import Foundation

// Store-level model check for SyncUpsStore with deterministic Clock and Persistence services.

@main
struct ExerciseSyncUpsEditing {
    @MainActor
    static func main() async {
        let fixedIso = "2026-12-25T09:41:00Z"
        let store = SyncUpsStore(
            catalog: StebeSample_defaultSyncUps.value,
            clock: FixedClock(fixedIso),
            persistence: InMemoryPersistence()
        )

        // 1. Sample decoded from default_syncups.textproto has 3 real distinct sync-ups.
        precondition(store.syncUps.count == 3, "expected 3 sync-ups from default_syncups.textproto")
        precondition(store.syncUp(id: "design")?.title == "Design")
        precondition(store.syncUp(id: "design")?.durationMinutes == Int32(1))
        precondition(store.syncUp(id: "eng")?.title == "Engineering")
        precondition(store.syncUp(id: "eng")?.durationMinutes == Int32(10))
        precondition(store.syncUp(id: "eng")?.theme == .periwinkle)
        precondition(store.syncUp(id: "prod")?.title == "Product")

        // 2. Missing ID returns nil rather than fabricating a new record.
        precondition(store.beginEditingSyncUp(id: "does-not-exist") == nil, "missing ID must return nil")

        // 3. Edit Engineering via the shared updateSyncUp path (list entry), including attendee mutations.
        var listDraft = store.beginEditingSyncUp(id: "eng")!
        precondition(listDraft.id == "eng" && listDraft.title == "Engineering")
        listDraft.title = "Platform Engineering"
        listDraft.durationMinutes = Int32(15)
        listDraft.theme = .sky
        listDraft.appendEmptyAttendee()
        listDraft.attendees[listDraft.attendees.count - 1].name = "Blob IV"
        listDraft.deleteAttendees(IndexSet(integer: 0))
        precondition(listDraft.attendees.count == 2)
        listDraft.attendees.insert(Attendee(id: "e1", name: "Blob"), at: 0)
        precondition(store.commitExistingSyncUp(listDraft), "updating existing Engineering must succeed")

        let afterListEdit = store.syncUp(id: "eng")!
        precondition(afterListEdit.title == "Platform Engineering")
        precondition(afterListEdit.durationMinutes == Int32(15))
        precondition(afterListEdit.theme == .sky)
        precondition(afterListEdit.attendeeCount == 3)
        precondition(store.syncUp(id: "design")?.title == "Design", "editing Engineering must not mutate Design")
        precondition(store.syncUp(id: "prod")?.title == "Product", "editing Engineering must not mutate Product")

        // 4. Edit Engineering again via detail entry -> updates both detail and list.
        var detailDraft = store.beginEditingSyncUp(id: "eng")!
        precondition(detailDraft.title == "Platform Engineering")
        detailDraft.title = "Core Platform"
        store.updateSyncUp(detailDraft)
        precondition(store.syncUp(id: "eng")?.title == "Core Platform")
        precondition(store.syncUps.first(where: { $0.id == "eng" })?.title == "Core Platform")

        // 5. Discarding a draft leaves store untouched.
        var cancelledDraft = store.beginEditingSyncUp(id: "eng")!
        cancelledDraft.title = "Discarded Title"
        cancelledDraft.durationMinutes = Int32(29)
        precondition(store.syncUp(id: "eng")?.title == "Core Platform")
        precondition(store.syncUp(id: "eng")?.durationMinutes == Int32(15))

        // 6. Recording Engineering uses injected Clock and appends a meeting with exact fixed timestamp.
        let engBeforeRec = store.syncUp(id: "eng")!
        precondition(store.currentSpeaker(for: engBeforeRec) == "Blob")
        store.nextSpeaker("eng")
        precondition(store.currentSpeaker(for: engBeforeRec) == "Blob Jr")
        store.saveMeeting(for: "eng")
        precondition(store.syncUp(id: "eng")?.meetings.count == 1)
        precondition(store.syncUp(id: "eng")?.meetings.first?.dateIso == fixedIso, "saveMeeting must use injected Clock")
        precondition(store.syncUp(id: "design")?.meetings.count == 1)

        // 6b. Second Clock proves saveMeeting reads the injected Clock dynamically, not a hardcoded string.
        let altIso = "2027-01-15T14:30:00Z"
        let altClockStore = SyncUpsStore(
            catalog: StebeSample_defaultSyncUps.value,
            clock: FixedClock(altIso),
            persistence: InMemoryPersistence()
        )
        altClockStore.saveMeeting(for: "eng")
        precondition(altClockStore.syncUp(id: "eng")?.meetings.first?.dateIso == altIso, "saveMeeting must reflect injected FixedClock")

        // 7. Editing metadata after recording preserves existing meetings.
        var postRecDraft = store.beginEditingSyncUp(id: "eng")!
        postRecDraft.title = "Core Platform v2"
        store.updateSyncUp(postRecDraft)
        precondition(store.syncUp(id: "eng")?.meetings.count == 1)

        // 8. Creating a new sync-up uses createSyncUp (distinct from updateSyncUp).
        var created = store.beginNewSyncUp()
        created.title = "Infra"
        created.durationMinutes = Int32(20)
        created.attendees = [Attendee(id: "i1", name: "Ada")]
        store.createSyncUp(created)
        precondition(store.syncUps.count == 4)

        // 9. Saving a vanished item via updateSyncUp does NOT re-insert it.
        var staleDraft = store.beginEditingSyncUp(id: "eng")!
        staleDraft.title = "Ghost Edit"
        store.deleteSyncUp(id: "eng")
        precondition(store.syncUps.count == 3)
        precondition(!store.commitExistingSyncUp(staleDraft), "saving a vanished sync-up must not re-insert it")
        precondition(store.syncUp(id: "eng") == nil)
        precondition(store.syncUps.count == 3)

        // 10. FilePersistence survives relaunch independently of InMemoryPersistence previews.
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("stebe-syncups-persist-\(UUID().uuidString)", isDirectory: true)
        let storeURL = tmpDir.appendingPathComponent("syncups.json")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let liveStore = SyncUpsStore(
            catalog: StebeSample_defaultSyncUps.value,
            clock: FixedClock(fixedIso),
            persistence: FilePersistence(url: storeURL)
        )
        var persistDraft = liveStore.beginEditingSyncUp(id: "eng")!
        persistDraft.title = "Engineering Persisted"
        persistDraft.durationMinutes = Int32(22)
        persistDraft.attendees.append(Attendee(id: "e4", name: "Charlie"))
        precondition(liveStore.commitExistingSyncUp(persistDraft))

        let relaunched = SyncUpsStore(
            catalog: StebeSample_defaultSyncUps.value,
            clock: FixedClock(fixedIso),
            persistence: FilePersistence(url: storeURL)
        )
        precondition(relaunched.syncUp(id: "eng")?.title == "Engineering Persisted")
        precondition(relaunched.syncUp(id: "eng")?.durationMinutes == Int32(22))
        precondition(relaunched.syncUp(id: "eng")?.attendeeCount == 3)
        try! await relaunched.reloadSyncUps()
        precondition(!relaunched.hasLoadError)

        let isolatedPreview = SyncUpsStore(
            catalog: StebeSample_defaultSyncUps.value,
            clock: FixedClock(fixedIso),
            persistence: InMemoryPersistence()
        )
        precondition(isolatedPreview.syncUp(id: "eng")?.title == "Engineering", "InMemoryPersistence preview must keep original sample data")

        // 11. Unreadable saved file sets hasLoadError, fails reloadSyncUps, and leaves file untouched on disk.
        let corruptURL = tmpDir.appendingPathComponent("corrupt.json")
        let corruptBytes = Data("{not valid json".utf8)
        try! corruptBytes.write(to: corruptURL)
        let corruptStore = SyncUpsStore(
            catalog: StebeSample_defaultSyncUps.value,
            clock: FixedClock(fixedIso),
            persistence: FilePersistence(url: corruptURL)
        )
        precondition(corruptStore.hasLoadError, "corrupt saved file must set hasLoadError")
        precondition(corruptStore.syncUps.isEmpty, "corrupt saved file must not silently replace user data with samples")
        precondition((try? Data(contentsOf: corruptURL)) == corruptBytes, "corrupt saved file must remain untouched until user chooses recovery")
        var reloadThrew = false
        do {
            try await corruptStore.reloadSyncUps()
        } catch {
            reloadThrew = true
        }
        precondition(reloadThrew, "reloadSyncUps must throw on corrupt saved file")

        // 12. Write failure surfaces persistenceErrorMessage instead of failing silently.
        let unwritableURL = corruptURL.appendingPathComponent("syncups.json")
        let badSaveStore = SyncUpsStore(
            catalog: StebeSample_defaultSyncUps.value,
            clock: FixedClock(fixedIso),
            persistence: FilePersistence(url: unwritableURL)
        )
        var failDraft = badSaveStore.beginEditingSyncUp(id: "eng")!
        failDraft.title = "Will Fail Disk Write"
        _ = badSaveStore.commitExistingSyncUp(failDraft)
        precondition(badSaveStore.persistenceErrorMessage != nil, "failed save must surface persistenceErrorMessage")

        print("PASS: SyncUpsStore model checks passed (injected Clock/Persistence, create vs update, vanished-record guard, Int32 duration, recording, delete, reloadSyncUps, local persistence, error handling).")
    }
}

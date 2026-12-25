import Foundation

// Build-time store contract exercise for RemindersStore with deterministic Clock & Persistence.

@main
struct ExerciseRemindersStore {
    @MainActor
    static func main() async {
        let fixedIso = "2026-12-25T09:41:00Z"
        let store = RemindersStore(
            catalog: StebeSample_defaultReminders.value,
            clock: FixedClock(fixedIso),
            persistence: InMemoryPersistence()
        )

        // 1. Canonical default_reminders.textproto counts match exact live computation against Clock.Fixed.
        precondition(store.lists.count == 4, "expected 4 lists from default_reminders.textproto")
        precondition(store.reminders.count == 10, "expected 10 raw reminders from default_reminders.textproto")
        precondition(store.todayCount == 3, "expected 3 Today reminders (1 overdue + 2 due today), got \(store.todayCount)")
        precondition(store.scheduledCount == 6, "expected 6 Scheduled reminders, got \(store.scheduledCount)")
        precondition(store.allCount == 8, "expected 8 All active reminders, got \(store.allCount)")
        precondition(store.flaggedCount == 3, "expected 3 Flagged reminders, got \(store.flaggedCount)")
        precondition(store.completedCount == 2, "expected 2 Completed reminders, got \(store.completedCount)")
        precondition(store.countForList(id: "reminders") == 2)
        precondition(store.countForList(id: "groceries") == 2)
        precondition(store.countForList(id: "work") == 2)
        precondition(store.countForList(id: "travel") == 2)
        precondition(store.isOverdue(store.reminder(id: "rem-1")!), "rem-1 (2026-12-24) must be overdue on 2026-12-25")
        precondition(!store.isOverdue(store.reminder(id: "rem-2")!), "rem-2 (2026-12-25 14:00) must not be overdue at 09:41")
        precondition(store.todaySymbolName == "25.calendar", "todaySymbolName must reflect injected FixedClock day")
        precondition(!store.isEditingLists)
        store.toggleEditingLists()
        precondition(store.isEditingLists)
        store.toggleEditingLists()
        precondition(!store.isEditingLists)

        // 2. Creating a reminder updates todayCount, scheduledCount, allCount, flaggedCount, and countForList.
        var created = store.beginNewReminder(listId: "groceries")
        created.title = "Buy sparkling water"
        created.notes = "Six-pack of glass bottles"
        created.dueDateIso = "2026-12-25T16:00:00Z"
        created.isFlagged = true
        created.priority = .medium
        store.createReminder(created)
        precondition(store.todayCount == 4, "creating a reminder due today must increment todayCount")
        precondition(store.scheduledCount == 7, "creating a dated reminder must increment scheduledCount")
        precondition(store.allCount == 9, "creating an active reminder must increment allCount")
        precondition(store.flaggedCount == 4, "creating a flagged reminder must increment flaggedCount")
        precondition(store.countForList(id: "groceries") == 3, "creating in groceries must increment groceries count")

        // 3. Toggling complete moves reminder into completedCount and stamps completedAtIso from injected Clock.
        store.toggleComplete(id: created.id)
        precondition(store.completedCount == 3, "completing reminder must increment completedCount")
        precondition(store.todayCount == 3, "completing reminder must remove it from todayCount")
        precondition(store.allCount == 8, "completing reminder must decrement allCount")
        precondition(store.flaggedCount == 3, "completing flagged reminder must remove it from active flaggedCount")
        precondition(store.countForList(id: "groceries") == 2)
        precondition(store.reminder(id: created.id)?.completedAtIso == fixedIso, "toggleComplete must use injected Clock")

        // 3b. Second Clock proves completedAtIso reads the injected Clock dynamically.
        let altIso = "2027-02-01T12:00:00Z"
        let altStore = RemindersStore(
            catalog: StebeSample_defaultReminders.value,
            clock: FixedClock(altIso),
            persistence: InMemoryPersistence()
        )
        altStore.toggleComplete(id: "rem-2")
        precondition(altStore.reminder(id: "rem-2")?.completedAtIso == altIso, "toggleComplete must reflect injected FixedClock")

        // 4. Toggling flag updates flaggedCount accurately.
        store.toggleFlag(id: "rem-3")
        precondition(store.flaggedCount == 4, "flagging rem-3 must increment flaggedCount")
        store.toggleFlag(id: "rem-3")
        precondition(store.flaggedCount == 3, "unflagging rem-3 must restore flaggedCount")

        // 5. Editing a reminder mutates only that reminder (and ignores vanished records).
        var editDraft = store.prepareEditDraft(store.reminder(id: "rem-2")!)
        editDraft.title = "Review Q1 & Q2 roadmap deck"
        editDraft.priority = .high
        precondition(store.commitExistingReminder(editDraft))
        precondition(store.reminder(id: "rem-2")?.title == "Review Q1 & Q2 roadmap deck")
        precondition(store.reminder(id: "rem-2")?.priority == .high)
        precondition(store.reminder(id: "rem-1")?.title == "Pick up prescription", "editing rem-2 must not alter rem-1")

        var ghostDraft = store.beginNewReminder(listId: "work")
        ghostDraft.title = "Ghost"
        precondition(!store.commitExistingReminder(ghostDraft), "updating a nonexistent reminder must not insert it")

        // 6. clearCompleted removes only completed reminders and preserves active ones.
        store.clearCompleted()
        precondition(store.completedCount == 0, "clearCompleted must remove all completed reminders")
        precondition(store.allCount == 8, "clearCompleted must preserve all active reminders")

        // 7. createList adds a list and deleteList removes the list and its reminders.
        var newList = store.beginNewList()
        newList.name = "Fitness"
        newList.color = .teal
        newList.icon = .heart
        store.createList(newList)
        precondition(store.lists.count == 5, "createList must add Fitness list")
        precondition(store.list(id: newList.id)?.name == "Fitness")

        var fitnessTask = store.beginNewReminder(listId: newList.id)
        fitnessTask.title = "Book climbing gym session"
        store.createReminder(fitnessTask)
        precondition(store.countForList(id: newList.id) == 1)
        store.deleteList(id: newList.id)
        precondition(store.lists.count == 4)
        precondition(store.reminder(id: fitnessTask.id) == nil, "deleteList must remove reminders belonging to deleted list")

        // 8. searchResults filters across title, notes, location, and list name accurately.
        let pharmacyMatches = store.searchResults(query: "pharmacy")
        precondition(pharmacyMatches.count == 1 && pharmacyMatches[0].id == "rem-1", "search must match notes and location")
        let workMatches = store.searchResults(query: "work")
        precondition(workMatches.count == 2, "search must match list name 'Work'")
        precondition(store.searchResults(query: "   ").isEmpty, "blank search query must return empty")

        // 9. FilePersistence persists across relaunches and leaves InMemoryPersistence previews isolated.
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("stebe-reminders-persist-\(UUID().uuidString)", isDirectory: true)
        let storeURL = tmpDir.appendingPathComponent("reminders.json")
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let liveStore = RemindersStore(
            catalog: StebeSample_defaultReminders.value,
            clock: FixedClock(fixedIso),
            persistence: FilePersistence(url: storeURL)
        )
        var persistedRem = liveStore.beginNewReminder(listId: "work")
        persistedRem.title = "Ship pure Stebe Reminders"
        persistedRem.dueDateIso = "2026-12-25T15:00:00Z"
        liveStore.createReminder(persistedRem)
        liveStore.toggleComplete(id: "rem-4")

        let relaunched = RemindersStore(
            catalog: StebeSample_defaultReminders.value,
            clock: FixedClock(fixedIso),
            persistence: FilePersistence(url: storeURL)
        )
        precondition(relaunched.reminder(id: persistedRem.id)?.title == "Ship pure Stebe Reminders")
        precondition(relaunched.reminder(id: "rem-4")?.isCompleted == true)
        try! await relaunched.reloadReminders()
        precondition(!relaunched.hasLoadError)

        let isolatedPreview = RemindersStore(
            catalog: StebeSample_defaultReminders.value,
            clock: FixedClock(fixedIso),
            persistence: InMemoryPersistence()
        )
        precondition(isolatedPreview.allCount == 8 && isolatedPreview.reminder(id: persistedRem.id) == nil)

        // 10. Corrupt saved file sets hasLoadError, fails reloadReminders, and stays untouched on disk.
        let corruptURL = tmpDir.appendingPathComponent("corrupt.json")
        let corruptBytes = Data("{corrupt json".utf8)
        try! corruptBytes.write(to: corruptURL)
        let corruptStore = RemindersStore(
            catalog: StebeSample_defaultReminders.value,
            clock: FixedClock(fixedIso),
            persistence: FilePersistence(url: corruptURL)
        )
        precondition(corruptStore.hasLoadError, "corrupt file must set hasLoadError")
        precondition(corruptStore.reminders.isEmpty && corruptStore.lists.isEmpty, "corrupt file must not silently substitute samples")
        precondition((try? Data(contentsOf: corruptURL)) == corruptBytes, "corrupt file must remain untouched on disk")
        var reloadThrew = false
        do {
            try await corruptStore.reloadReminders()
        } catch {
            reloadThrew = true
        }
        precondition(reloadThrew, "reloadReminders must throw on corrupt saved file")

        // 11. Unwritable destination surfaces persistenceErrorMessage instead of failing silently.
        let unwritableURL = corruptURL.appendingPathComponent("reminders.json")
        let badSaveStore = RemindersStore(
            catalog: StebeSample_defaultReminders.value,
            clock: FixedClock(fixedIso),
            persistence: FilePersistence(url: unwritableURL)
        )
        badSaveStore.toggleFlag(id: "rem-1")
        precondition(badSaveStore.persistenceErrorMessage != nil, "failed save must set persistenceErrorMessage")

        print("PASS: RemindersStore contract tests passed (live computed counts, Clock injection, create/edit/complete/flag/delete/clear, lists, search, FilePersistence, corrupt-file handling).")
    }
}

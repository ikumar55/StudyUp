import SwiftData
import SwiftUI

struct HomeView: View {
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<Folder> { $0.parent == nil }, sort: \Folder.name) private var topics: [Folder]
    @Query private var allCards: [Card]
    @AppStorage(StudySettings.newCardsPerDayKey) private var newCardsPerDay = StudySettings.defaultNewCardsPerDay
    @AppStorage(StudySettings.desiredRetentionKey) private var desiredRetention = StudySettings.defaultDesiredRetention
    @AppStorage(StudySettings.remindersEnabledKey) private var remindersEnabled = StudySettings.defaultRemindersEnabled

    @State private var presenter = Presenter()
    @State private var isAddingTopic = false
    @State private var topicToDelete: Folder?

    private let scheduler = ReminderScheduler.shared
    private let router = NotificationRouter.shared

    var body: some View {
        let remainingNew = StudyQueue.newCardsForToday(dailyLimit: newCardsPerDay, context: context)
        // Cards in paused folders, or outside the focused ones, don't come up here.
        let comingUp = allCards.filter(FolderModes.shared.includes)
        let leftToday = StudyQueue.leftToday(from: comingUp, newLimit: remainingNew)
        let isReady = isReady(comingUp, remainingNew)
        NavigationStack(path: $presenter.folderPath) {
            List {
                if !allCards.isEmpty {
                    Section {
                        NavigationLink {
                            TodayScheduleView()
                        } label: {
                            TodaySummaryRow(
                                cardsLeft: StudyQueue.count(leftToday, in: comingUp),
                                isReady: isReady,
                                answered: StudyQueue.doneToday(context: context),
                                upcoming: scheduler.upcomingToday,
                                remindersEnabled: remindersEnabled && scheduler.canSchedule,
                                isBlockedInSettings: remindersEnabled && scheduler.authorizationStatus == .denied,
                                nextReminder: scheduler.nextReminderDate
                            )
                        }
                        let hasExtra = !isReady
                            && !StudyQueue.extraNewCards(from: comingUp, dailyLimit: newCardsPerDay, context: context).isEmpty
                        // Only when there's something to study: the row above already says when more
                        // comes, and "nothing to study" under "8 cards left" read as a contradiction.
                        if isReady || hasExtra {
                            StudyButtonRow(
                                isReady: isReady, hasCardsLeftToday: !leftToday.isEmpty,
                                readySummary: "Go through today's cards now", hasExtraNewCards: hasExtra
                            ) {
                                presenter.session = isReady
                                    ? .make(
                                        title: "All Topics", scope: .all, context: context,
                                        newCardsPerDay: newCardsPerDay, desiredRetention: desiredRetention
                                    )
                                    : .makeExtra(
                                        title: "New Cards", scope: .all, context: context,
                                        newCardsPerDay: newCardsPerDay, desiredRetention: desiredRetention
                                    )
                            }
                        }
                    }
                }
                if !allCards.isEmpty, remindersEnabled, scheduler.authorizationStatus == .notDetermined {
                    Section {
                        Button("Turn On Study Notifications", systemImage: "bell.badge") {
                            Task {
                                await scheduler.requestAuthorization()
                                scheduler.reschedule(context: context)
                            }
                        }
                    } footer: {
                        Text("Get a few cards at a time throughout the day, only when something is due.")
                    }
                }
                if !topics.isEmpty {
                    Section {
                        // Sorted like subfolders, so "ml" doesn't land after "OS".
                        ForEach(topics.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) { topic in
                            NavigationLink(value: topic) {
                                FolderRow(folder: topic, dueCount: StudyQueue.count(leftToday, in: topic.allCards))
                            }
                            .contextMenu { FolderModeButtons(folder: topic) }
                            .swipeActions {
                                Button("Delete", systemImage: "trash", role: .destructive) { topicToDelete = topic }
                            }
                        }
                    } header: {
                        HStack {
                            Text("Topics")
                            Spacer()
                            Button("New Topic", systemImage: "folder.badge.plus") { isAddingTopic = true }
                                .labelStyle(.iconOnly)
                        }
                    }
                }
            }
            .overlay {
                if topics.isEmpty { emptyState }
            }
            .navigationTitle("StudyUp")
            .navigationDestination(for: Folder.self) { FolderView(folder: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Settings", systemImage: "gearshape") { presenter.sheet = .settings }
                }
                if let folder = newCardFolder {
                    ToolbarItem(placement: .primaryAction) {
                        Button("New Card", systemImage: "plus") { presenter.sheet = .newCard(folder, picksFolder: true) }
                    }
                }
            }
            .folderNameAlert("New Topic", isPresented: $isAddingTopic) { name in
                context.insert(Folder(name: name))
            }
            .deleteFolderConfirmation($topicToDelete)
        }
        .environment(presenter)
        .sheet(item: $presenter.sheet, onDismiss: sheetDismissed) { sheet in
            Group {
                switch sheet {
                case .settings: SettingsView()
                case .newCard(let folder, let picksFolder): CardEditorView(folder: folder, picksFolder: picksFolder)
                case .editCard(let card): CardEditorView(card: card)
                }
            }
            .environment(presenter)
        }
        .fullScreenCover(item: $presenter.session, onDismiss: reschedule) { StudySessionView(session: $0) }
        .onChange(of: presenter.session == nil) { _, isClosed in router.isStudying = !isClosed }
        .task(id: router.pendingReminder) { openPendingReminder() }
        // Adding sample cards or deleting a folder changes what's due without closing a sheet.
        .onChange(of: allCards.count) { reschedule() }
    }

    /// Where a card written from Home goes unless you pick another folder: with the newest card, here
    /// or on the Mac, which is most likely what you're learning now.
    private var newCardFolder: Folder? {
        allCards.max { $0.createdAt < $1.createdAt }?.folder ?? topics.first
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No topics yet", systemImage: "books.vertical")
        } description: {
            Text("Create a topic like \"OS Fundamentals\", add subfolders for concepts, then add cards as you learn.")
        } actions: {
            Button("New Topic") { isAddingTopic = true }
                .buttonStyle(.borderedProminent)
            Button("Add Sample Cards") { SampleData.insert(into: context) }
        }
    }

    private func isReady(_ cards: [Card], _ remainingNew: Int) -> Bool {
        !StudyQueue.build(from: cards, newLimit: remainingNew, missed: StudyQueue.missedToday(from: cards)).isEmpty
    }

    private func reschedule() {
        scheduler.reschedule(context: context)
    }

    private func sheetDismissed() {
        reschedule()
        presenter.sheetDismissed()
    }

    /// Every card still to study today: due reviews, cards being learned, and today's new cards.
    private func dueToday(_ remainingNew: Int) -> [Card] {
        StudyQueue.reminderCandidates(from: allCards, dayStart: Calendar.current.startOfDay(for: .now), newLimit: remainingNew)
            .map(\.card)
    }

    /// Opens a short session with exactly the cards a tapped reminder was planned for (those still
    /// due today). Older reminders without that list start with their card and fill up from what's due.
    private func openPendingReminder() {
        guard let tap = router.pendingReminder else { return }
        router.pendingReminder = nil
        let remainingNew = StudyQueue.newCardsForToday(dailyLimit: newCardsPerDay, context: context)
        let stillDue = Set(dueToday(remainingNew).map(ObjectIdentifier.init))
        let byID = Dictionary(allCards.compactMap { card in card.syncID.map { ($0, card) } }, uniquingKeysWith: { first, _ in first })
        let planned = tap.cardIDs.compactMap { byID[$0] }.filter { stillDue.contains(ObjectIdentifier($0)) && StudyQueue.canStudyEarly($0) }
        if !planned.isEmpty {
            presenter.present(.make(
                title: "Quick Review", cards: planned, context: context,
                newCardsPerDay: newCardsPerDay, desiredRetention: desiredRetention
            ))
            return
        }
        let cardID = tap.cardID
        let card = try? context.fetch(FetchDescriptor<Card>(predicate: #Predicate { $0.persistentModelID == cardID })).first
        presenter.present(.make(
            title: "Quick Review", scope: .all, context: context,
            newCardsPerDay: newCardsPerDay, desiredRetention: desiredRetention,
            startingWith: card, limit: ReminderSettings.load().cardsPerReminder
        ))
    }
}

#Preview {
    HomeView()
        .modelContainer(try! Persistence.makeContainer(inMemory: true))
}

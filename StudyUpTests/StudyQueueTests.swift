import Foundation
import SwiftData
import Testing
@testable import StudyUp

@MainActor
struct StudyQueueTests {
    let container: ModelContainer
    let context: ModelContext
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        container = try Persistence.makeContainer(inMemory: true)
        context = container.mainContext
    }

    private func makeCard(_ name: String, state: CardState = .new, due: Date? = nil, in folder: Folder? = nil) -> Card {
        let card = Card(front: name, back: "", createdAt: now.addingTimeInterval(-3600))
        context.insert(card)
        card.folder = folder
        card.stateRaw = state.rawValue
        card.due = due ?? now
        return card
    }

    @Test func ordersLearningThenReviewThenNew() {
        let new = makeCard("new")
        let review = makeCard("review", state: .review, due: now.addingTimeInterval(-60))
        let learning = makeCard("learning", state: .learning, due: now)
        let queue = StudyQueue.build(from: [new, review, learning], newLimit: 10, now: now)
        #expect(queue.map(\.front) == ["learning", "review", "new"])
    }

    @Test func skipsCardsNotYetDue() {
        let laterToday = makeCard("learning later", state: .learning, due: now.addingTimeInterval(3 * 3600))
        let nextWeek = makeCard("review next week", state: .review, due: now.addingTimeInterval(7 * 86_400))
        // Missed a moment ago: it waits for the next reminder instead of coming straight back.
        let soon = makeCard("learning soon", state: .learning, due: now.addingTimeInterval(5 * 60))
        let due = makeCard("learning due", state: .learning, due: now.addingTimeInterval(-60))
        let queue = StudyQueue.build(from: [laterToday, nextWeek, soon, due], newLimit: 10, now: now)
        #expect(queue.map(\.front) == ["learning due"])
    }

    @Test func limitsNewCards() {
        let cards = (0..<5).map { makeCard("new \($0)") }
        #expect(StudyQueue.build(from: cards, newLimit: 2, now: now).count == 2)
        #expect(StudyQueue.build(from: cards, newLimit: 0, now: now).isEmpty)
    }

    @Test func folderIncludesNestedCards() {
        let topic = Folder(name: "OS")
        let subtopic = Folder(name: "Memory")
        context.insert(topic)
        context.insert(subtopic)
        subtopic.parent = topic
        _ = makeCard("top", in: topic)
        _ = makeCard("nested", in: subtopic)
        #expect(Set(topic.allCards.map(\.front)) == ["top", "nested"])
        #expect(subtopic.path == "OS › Memory")
    }

    @Test func reminderCandidatesCoverWholeDay() {
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        let learning = makeCard("learning", state: .learning, due: now.addingTimeInterval(600))
        let dueTomorrow = makeCard("review tomorrow", state: .review, due: tomorrow.addingTimeInterval(15 * 3600))
        let dueLater = makeCard("review in 3 days", state: .review, due: tomorrow.addingTimeInterval(3 * 86_400))
        let newCards = (0..<3).map { makeCard("new \($0)") }

        let candidates = StudyQueue.reminderCandidates(
            from: [dueLater, dueTomorrow, learning] + newCards, dayStart: tomorrow, newLimit: 2, calendar: calendar
        )
        #expect(candidates.map(\.card.front) == ["learning", "review tomorrow", "new 0", "new 1"])
        // Overdue learning cards and reviews due any time tomorrow are ready from the start of the day.
        #expect(candidates.allSatisfy { $0.availableAt == tomorrow })
    }

    @Test func limitedSessionOffersToKeepGoing() {
        let cards = (0..<4).map { makeCard("new \($0)") }
        let session = StudySession(title: "Test", cards: Array(cards.prefix(1)), fsrs: FSRS()) {
            cards.filter { $0.state == .new }
        }
        session.grade(.easy, context: context, now: now)
        #expect(session.current == nil)
        #expect(session.moreDueCount == 3)
        session.keepGoing()
        #expect(session.queue.count == 3)
        #expect(session.moreDueCount == 0)
    }

    @Test func newCardsStudiedTodayReducesRemaining() {
        let card = makeCard("new")
        let session = StudySession(title: "Test", cards: [card], fsrs: FSRS())
        session.grade(.good, context: context, now: now)
        #expect(StudyQueue.newCardsStudiedToday(context: context, now: now) == 1)
        #expect(StudyQueue.remainingNewCards(dailyLimit: 10, context: context, now: now) == 9)
    }

    /// Home's "N done" adds up to the Today screen's stops.
    @Test func doneTodayCountsACardOncePerStop() {
        let card = makeCard("new")
        let other = makeCard("studied in the app")
        // Answered twice in one stretch: one stop, two cards.
        other.record(.again, fsrs: FSRS(), context: context, now: now)
        other.record(.good, fsrs: FSRS(), context: context, now: now.addingTimeInterval(1200))
        #expect(StudyQueue.doneToday(context: context, sent: [], now: now.addingTimeInterval(1300)) == 1)
        // From a notification, then from the one for its check.
        let first = PlannedReminder(fireDate: now.addingTimeInterval(2000), cardIDs: [card.syncID!])
        let check = PlannedReminder(fireDate: now.addingTimeInterval(14_000), cardIDs: [card.syncID!])
        card.record(.good, fsrs: FSRS(), context: context, now: now.addingTimeInterval(2100))
        #expect(StudyQueue.doneToday(context: context, sent: [first, check], now: now.addingTimeInterval(14_100)) == 2)
        card.record(.good, fsrs: FSRS(), context: context, now: now.addingTimeInterval(14_100))
        #expect(StudyQueue.doneToday(context: context, sent: [first, check], now: now.addingTimeInterval(14_200)) == 3)
    }

    // MARK: New cards that fit in reminders

    /// `now` is midnight in Los Angeles; reminders 9:00–21:00, up to 8 a day, 1 card each.
    private let losAngeles: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }()

    private func newCardsThatFit(remaining: Int = 10, at hour: Double, reviewsDue: Int = 0, alreadySent: Int = 0, enabled: Bool = true) -> Int {
        var settings = ReminderSettings()
        settings.cardsPerReminder = 1
        settings.isEnabled = enabled
        let cards = (0..<reviewsDue).map { makeCard("review \($0)", state: .review, due: now) } + (0..<20).map { makeCard("new \($0)") }
        return StudyQueue.newCardsThatFit(
            remaining: remaining, cards: cards, dayStart: now, now: now.addingTimeInterval(hour * 3600),
            settings: settings, alreadySent: alreadySent, calendar: losAngeles
        )
    }

    @Test func newCardsFillTheRoomLeftInRemindersTwoPlacesEach() {
        // 8 places, 2 taken by reviews: 3 new cards, each seen twice.
        #expect(newCardsThatFit(at: 8, reviewsDue: 2) == 3)
        #expect(newCardsThatFit(remaining: 2, at: 8) == 2, "never more than the daily setting")
    }

    @Test func noRoomLeftMeansNewCardsWait() {
        #expect(newCardsThatFit(at: 22) == 0, "after the last reminder")
        #expect(newCardsThatFit(at: 8, reviewsDue: 8) == 0, "reviews fill every reminder")
        #expect(newCardsThatFit(at: 13, alreadySent: 6) == 1, "2 reminders left today")
    }

    /// A new card's same-day check comes 3 hours later, so it must start by 5:15 PM to be checked at 8:15 PM.
    @Test func newCardsStopStartingWhenTheirCheckWouldMissTheLastReminder() {
        #expect(newCardsThatFit(at: 16) == 1, "5:15 PM is the only reminder left early enough")
        #expect(newCardsThatFit(at: 17.5) == 0, "two reminders left, but too late for a check")
    }

    @Test func withRemindersOffTheDailySettingApplies() {
        #expect(newCardsThatFit(at: 22, enabled: false) == 10)
    }

    @Test func aCardAnsweredFromANotificationDuringASessionIsGradedOnce() {
        let card = makeCard("new")
        let session = StudySession(title: "Test", cards: [card], fsrs: FSRS())
        // The same card is answered from its notification while the session shows it.
        card.record(.good, fsrs: FSRS(), context: context, now: now)
        session.grade(.again, context: context, now: now)
        #expect(card.reps == 1)
        #expect(card.reviewLogs.count == 1)
        #expect(session.current == nil)
    }

    // MARK: Cards from notifications you didn't answer

    private func sent(_ cards: [Card], at time: Date) -> PlannedReminder {
        PlannedReminder(fireDate: time, cardIDs: cards.compactMap(\.syncID))
    }

    @Test func aCardStaysUnansweredUntilAnsweredAfterItsNotification() {
        let sentAt = now.addingTimeInterval(-3600)
        let card = makeCard("new")
        #expect(StudyQueue.isUnanswered(card, sentAt: sentAt, now: now))
        card.record(.good, fsrs: FSRS(), context: context, now: now.addingTimeInterval(-60))
        #expect(!StudyQueue.isUnanswered(card, sentAt: sentAt, now: now))

        let reviewedBefore = makeCard("review", state: .review, due: now.addingTimeInterval(-7200))
        reviewedBefore.lastReview = sentAt.addingTimeInterval(-86_400)
        #expect(StudyQueue.isUnanswered(reviewedBefore, sentAt: sentAt, now: now), "still due, not answered since")
        let notDueToday = makeCard("next week", state: .review, due: now.addingTimeInterval(7 * 86_400))
        #expect(!StudyQueue.isUnanswered(notDueToday, sentAt: sentAt, now: now), "nothing left to do today")
    }

    @Test func aCardSentAgainCountsFromItsLatestNotification() {
        let card = makeCard("new")
        let other = makeCard("other")
        let morning = now.addingTimeInterval(-6 * 3600)
        let noon = now.addingTimeInterval(-3600)
        // Answered Wrong after the morning one, then missed at noon.
        card.record(.again, fsrs: FSRS(), context: context, now: morning.addingTimeInterval(60))
        card.due = noon
        let missed = StudyQueue.missedToday(
            from: [card, other], sent: [sent([card, other], at: morning), sent([card], at: noon)], now: now
        )
        #expect(missed == [ObjectIdentifier(card), ObjectIdentifier(other)])
        card.record(.good, fsrs: FSRS(), context: context, now: now)
        #expect(StudyQueue.missedToday(from: [card, other], sent: [sent([card], at: noon)], now: now).isEmpty)
    }

    @Test func missedNewCardsComeInWhateverTheNewCardLimit() {
        let cards = (0..<4).map { makeCard("new \($0)") }
        let missed: Set = [ObjectIdentifier(cards[2])]
        #expect(StudyQueue.build(from: cards, newLimit: 0, missed: missed, now: now).map(\.front) == ["new 2"])
        #expect(StudyQueue.build(from: cards, newLimit: 2, missed: missed, now: now).map(\.front) == ["new 2", "new 0"])
    }

    @Test func aSessionShowsEachCardOnce() {
        let card = makeCard("new")
        let other = makeCard("other")
        let session = StudySession(title: "Test", cards: [card, other], fsrs: FSRS())
        session.grade(.again, context: context, now: now)
        #expect(session.current === other, "a missed card waits for the next reminder")
        session.grade(.good, context: context, now: now)
        #expect(session.current == nil)
        #expect(session.reviewedCount == 2)
        #expect(card.due > now)
    }

    // MARK: Undo

    @Test func undoPutsTheCardBackAsItWas() throws {
        let card = makeCard("card")
        let session = StudySession(title: "Test", cards: [card], fsrs: FSRS())
        let before = card.schedule
        #expect(!session.canUndo)
        session.grade(.easy, context: context, now: now)
        #expect(session.current == nil)
        session.undo(context: context, now: now.addingTimeInterval(5))
        #expect(session.current === card)
        #expect(card.schedule == before)
        #expect(session.reviewedCount == 0)
        #expect(!session.canUndo)
        #expect(try context.fetchCount(FetchDescriptor<ReviewLog>()) == 0)
        // Newer than the undone answer, so it wins on the Mac too.
        #expect(card.progressUpdatedAt == now.addingTimeInterval(5))
        // Answering it again counts.
        session.grade(.again, context: context, now: now)
        #expect(card.reps == 1)
        #expect(try context.fetchCount(FetchDescriptor<ReviewLog>()) == 1)
    }

    @Test func undoLeavesAnAnswerGivenMeanwhileFromANotification() {
        let card = makeCard("card")
        let session = StudySession(title: "Test", cards: [card], fsrs: FSRS())
        session.grade(.good, context: context, now: now)
        card.record(.good, fsrs: FSRS(), context: context, now: now.addingTimeInterval(60))
        session.undo(context: context, now: now.addingTimeInterval(90))
        #expect(card.reps == 2)
    }

    // MARK: Cards from the same cloze sentence

    private func makeCloze(_ question: String) -> [Card] {
        Cloze.expand(question).enumerated().map { index, side in
            let card = makeCard(side.front)
            card.back = side.back
            card.createdAt = now.addingTimeInterval(Double(index))
            return card
        }
    }

    @Test func siblingsShareAKeyAndOtherCardsHaveNone() {
        let cards = makeCloze("A **strong** {{mutex}} and a {{semaphore::counter}}.")
        #expect(cards.count == 2)
        #expect(cards[0].siblingKey != nil && cards[0].siblingKey == cards[1].siblingKey)
        #expect(makeCard("plain").siblingKey == nil)
    }

    @Test func onlyOneNewCardPerClozeSentenceStartsEachDay() {
        let cloze = makeCloze("A {{mutex}} and a {{semaphore}}.")
        let other = makeCard("other")
        let all = cloze + [other]
        #expect(Set(StudyQueue.build(from: all, newLimit: 10, now: now)) == [cloze[0], other])
        let dayStart = Calendar.current.startOfDay(for: now)
        #expect(Set(StudyQueue.reminderCandidates(from: all, dayStart: dayStart, newLimit: 10).map(\.card)) == [cloze[0], other])

        // Answered today: the second still waits. Days later, it's free to start.
        cloze[0].record(.easy, fsrs: FSRS(), context: context, now: now)
        #expect(StudyQueue.build(from: all, newLimit: 10, now: now) == [other])
        #expect(StudyQueue.build(from: all, newLimit: 10, now: now.addingTimeInterval(2 * 86_400)).contains(cloze[1]))
    }

    @Test func aHeldBackSiblingDoesNotUseUpANewCardPlace() {
        let cloze = makeCloze("A {{mutex}} and a {{semaphore}}.")
        let other = makeCard("other")
        other.createdAt = now.addingTimeInterval(60)
        #expect(StudyQueue.build(from: cloze + [other], newLimit: 2, now: now) == [cloze[0], other])
    }

    @Test func siblingsDueTheSameDayAreNotBackToBack() {
        let cloze = makeCloze("A {{mutex}} and a {{semaphore}}.")
        let other = makeCard("other", state: .review, due: now)
        for card in cloze {
            card.stateRaw = CardState.review.rawValue
            card.due = now.addingTimeInterval(-3600)
        }
        #expect(StudyQueue.build(from: cloze + [other], newLimit: 0, now: now).map { $0 === other } == [false, true, false])
    }

    // MARK: Today's number of new cards

    /// The bug this guards against: doing one of "2 cards later today" freed a notification, and the next
    /// plan gave it to another new card, so it still said 2.
    @Test func answeringCardsDoesntBringInMoreNewOnes() {
        let first = NewCardDay.current(nil, dayStart: now, basis: "a", started: 0, fit: 1)
        #expect(first.limit(fit: 1, started: 0) == 1)
        let later = NewCardDay.current(first, dayStart: now, basis: "a", started: 0, fit: 3)
        #expect(later.limit(fit: 3, started: 0) == 1, "more room, same number")
        #expect(later.limit(fit: 3, started: 1) == 0, "it's been started")
        #expect(later.limit(fit: 0, started: 0) == 0, "no room left")
    }

    @Test func newCardsAreDecidedAgainForANewDayOrOtherSettings() {
        let first = NewCardDay.current(nil, dayStart: now, basis: "a", started: 0, fit: 1)
        #expect(NewCardDay.current(first, dayStart: now, basis: "b", started: 1, fit: 3).total == 4)
        #expect(NewCardDay.current(first, dayStart: now.addingTimeInterval(86_400), basis: "a", started: 0, fit: 5).total == 5)
    }

    @Test func extraNewCardsGoUpToTheDailySetting() {
        let cards = (0..<8).map { makeCard("new \($0)") } + [makeCard("review", state: .review)]
        #expect(StudyQueue.extraNewCards(from: cards, dailyLimit: 5, context: context, now: now).count == 5)
        cards[0].record(.good, fsrs: FSRS(), context: context, now: now)
        #expect(StudyQueue.extraNewCards(from: cards, dailyLimit: 5, context: context, now: now).count == 4)
    }

    /// Right again a minute after the last answer used to count as the same-day check.
    @Test func aCardBeingLearnedCantBeStudiedBeforeItsDue() {
        let card = makeCard("new")
        #expect(StudyQueue.canStudyEarly(card, now: now))
        card.record(.good, fsrs: FSRS(), context: context, now: now)
        #expect(!StudyQueue.canStudyEarly(card, now: now.addingTimeInterval(60)))
        #expect(StudyQueue.canStudyEarly(card, now: now.addingTimeInterval(3.1 * 3600)))
        #expect(StudyQueue.canStudyEarly(makeCard("review", state: .review, due: now.addingTimeInterval(3600)), now: now))
    }

    // MARK: What was studied in the app, on the Today screen

    @Test func studyingIsGroupedIntoStretchesWithoutNotificationAnswers() {
        let cards = (0..<4).map { makeCard("card \($0)") }
        let log = { (card: Card, minutes: Double) in
            let log = ReviewLog(reviewedAt: self.now.addingTimeInterval(minutes * 60), rating: .good, stateBefore: .new)
            self.context.insert(log)
            log.card = card
            return log
        }
        let logs = [log(cards[1], 5), log(cards[0], 0), log(cards[0], 6), log(cards[2], 90), log(cards[3], 91)]
        let sent = [PlannedReminder(fireDate: now.addingTimeInterval(85 * 60), cardIDs: [cards[3].syncID!])]
        let sessions = StudiedSession.sessions(from: logs, sent: sent)
        #expect(sessions.map { $0.cards.map(\.front) } == [["card 0", "card 1"], ["card 2"]])
        #expect(sessions.map(\.start) == [now, now.addingTimeInterval(90 * 60)])
    }
}

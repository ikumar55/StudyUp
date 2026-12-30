import Foundation
import Observation
import SwiftData

/// A run through the cards that are due, each shown once.
@Observable
final class StudySession: Identifiable {
    let title: String
    private(set) var queue: [Card]
    private(set) var reviewedCount = 0
    /// Due cards beyond this session's limit, counted when the session runs out.
    private(set) var moreDueCount = 0
    private let fsrs: FSRS
    private var refill: (() -> [Card])?
    /// Each card's review count when the session took it, so a card answered meanwhile from a
    /// notification isn't graded a second time here.
    private var repsWhenQueued: [ObjectIdentifier: Int]
    /// The answers given so far, so the last one can be undone.
    private var answers: [Answer] = []

    private struct Answer {
        let card: Card
        let scheduleBefore: CardSchedule
        /// The review this answer recorded, or nil if the card had been answered from a notification.
        let log: ReviewLog?
        let repsAfter: Int
    }

    init(title: String, cards: [Card], fsrs: FSRS, refill: (() -> [Card])? = nil) {
        self.title = title
        self.queue = cards
        self.fsrs = fsrs
        self.refill = refill
        repsWhenQueued = Self.reps(of: cards)
    }

    private static func reps(of cards: [Card]) -> [ObjectIdentifier: Int] {
        Dictionary(cards.map { (ObjectIdentifier($0), $0.reps) }, uniquingKeysWith: { first, _ in first })
    }

    /// Builds a session from the cards currently due in `scope`, respecting the daily new-card limit.
    /// - Parameters:
    ///   - first: A card to show first if it's still due (e.g. the one a reminder showed).
    ///   - limit: Maximum cards before offering to keep going.
    static func make(
        title: String, scope: StudyScope, context: ModelContext,
        newCardsPerDay: Int, desiredRetention: Double,
        startingWith first: Card? = nil, limit: Int? = nil
    ) -> StudySession {
        let buildQueue = {
            let remainingNew = StudyQueue.newCardsForToday(dailyLimit: newCardsPerDay, context: context)
            let cards = StudyQueue.cards(in: scope, context: context)
            return StudyQueue.build(from: cards, newLimit: remainingNew, missed: StudyQueue.missedToday(from: cards))
        }
        var queue = buildQueue()
        if let first, let index = queue.firstIndex(where: { $0 === first }) {
            queue.insert(queue.remove(at: index), at: 0)
        }
        let fsrs = StudySettings.fsrs(desiredRetention: desiredRetention)
        guard let limit, queue.count > limit else {
            return StudySession(title: title, cards: queue, fsrs: fsrs)
        }
        return StudySession(title: title, cards: Array(queue.prefix(limit)), fsrs: fsrs, refill: buildQueue)
    }

    /// New cards past today's planned ones, a few at a time (`StudyQueue.extraNewCards`).
    static func makeExtra(
        title: String, scope: StudyScope, context: ModelContext, newCardsPerDay: Int, desiredRetention: Double
    ) -> StudySession {
        let buildQueue = {
            StudyQueue.extraNewCards(from: StudyQueue.cards(in: scope, context: context), dailyLimit: newCardsPerDay, context: context)
        }
        return StudySession(
            title: title, cards: Array(buildQueue().prefix(5)), fsrs: StudySettings.fsrs(desiredRetention: desiredRetention),
            refill: buildQueue
        )
    }

    /// A session over specific cards (e.g. a reminder's), offering everything else that's due after.
    static func make(
        title: String, cards: [Card], context: ModelContext, newCardsPerDay: Int, desiredRetention: Double
    ) -> StudySession {
        StudySession(title: title, cards: cards, fsrs: StudySettings.fsrs(desiredRetention: desiredRetention)) {
            let remainingNew = StudyQueue.newCardsForToday(dailyLimit: newCardsPerDay, context: context)
            let cards = StudyQueue.cards(in: .all, context: context)
            return StudyQueue.build(from: cards, newLimit: remainingNew, missed: StudyQueue.missedToday(from: cards))
        }
    }

    var current: Card? { queue.first }

    func previews(now: Date = .now) -> [Rating: CardSchedule] {
        guard let current else { return [:] }
        return fsrs.preview(current.schedule, now: now)
    }

    func grade(_ rating: Rating, context: ModelContext, now: Date = .now) {
        guard let card = queue.first else { return }
        let scheduleBefore = card.schedule
        var log: ReviewLog?
        if card.reps == repsWhenQueued[ObjectIdentifier(card)] {
            log = card.record(rating, fsrs: fsrs, context: context, now: now)
        }
        answers.append(Answer(card: card, scheduleBefore: scheduleBefore, log: log, repsAfter: card.reps))
        // Each card is shown once per session; one you get wrong comes back in the next reminder.
        queue.removeFirst()
        reviewedCount += 1
        if queue.isEmpty, let refill {
            moreDueCount = refill().count
        }
    }

    var canUndo: Bool { !answers.isEmpty }

    /// Takes back the last answer (a mis-tap) and shows its card again.
    func undo(context: ModelContext, now: Date = .now) {
        guard let answer = answers.popLast() else { return }
        reviewedCount -= 1
        moreDueCount = 0
        // Deleted meanwhile by a sync: nothing to go back to.
        guard answer.card.modelContext != nil, !answer.card.isDeleted else { return }
        // Not if it was answered again meanwhile, from a notification.
        if let log = answer.log, answer.card.reps == answer.repsAfter {
            answer.card.restore(answer.scheduleBefore, now: now)
            context.delete(log)
        }
        queue.insert(answer.card, at: 0)
    }

    /// Continues past the session's limit with everything else that's due.
    func keepGoing() {
        guard let refill else { return }
        queue = refill()
        repsWhenQueued = Self.reps(of: queue)
        self.refill = nil
        moreDueCount = 0
    }
}

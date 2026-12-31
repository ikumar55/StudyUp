import Foundation
import SwiftData

enum StudyScope {
    /// Every card that comes up: not in a paused folder, and in a focused one if any are focused.
    case all
    /// A folder's cards, paused or not, for studying it on purpose.
    case folder(Folder)
}

/// Decides which cards are ready to study right now.
enum StudyQueue {
    static func cards(in scope: StudyScope, context: ModelContext) -> [Card] {
        switch scope {
        case .all: comingUp(context: context)
        case .folder(let folder): folder.allCards
        }
    }

    /// The cards that come up in notifications, Home's Study now and the counts (see `FolderModes`).
    static func comingUp(context: ModelContext) -> [Card] {
        ((try? context.fetch(FetchDescriptor<Card>())) ?? []).filter(FolderModes.shared.includes)
    }

    /// Learning cards first, then reviews due today, then new cards up to `newLimit`. New cards from
    /// notifications that went unanswered (`missed`, see `missedToday`) come first and always come in,
    /// since they were already today's.
    static func build(
        from cards: [Card], newLimit: Int, missed: Set<ObjectIdentifier> = [], now: Date = .now, calendar: Calendar = .current
    ) -> [Card] {
        let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        var learning: [Card] = []
        var review: [Card] = []
        var new: [Card] = []
        for card in cards {
            switch card.state {
            case .learning, .relearning:
                // Only once due: a card missed a moment ago waits for the next reminder.
                if card.due <= now { learning.append(card) }
            case .review:
                if card.due < startOfTomorrow { review.append(card) }
            case .new:
                new.append(card)
            }
        }
        learning.sort { $0.due < $1.due }
        review = siblingsLast(review.sorted { $0.due < $1.due })
        new.sort { $0.createdAt < $1.createdAt }
        let missedNew = new.filter { missed.contains(ObjectIdentifier($0)) }
        let otherNew = withoutSiblings(
            new.filter { !missed.contains(ObjectIdentifier($0)) },
            of: cards, alongside: missedNew, dayStart: calendar.startOfDay(for: now), calendar: calendar
        )
        return learning + review + missedNew + otherNew.prefix(max(newLimit - missedNew.count, 0))
    }

    // MARK: Cards from the same cloze sentence
    // One gives away another's answer, so they start on different days and stay apart after that.

    /// New cards that can start on a day: one per cloze sentence, and none whose sentence already comes
    /// up that day through another card.
    private static func withoutSiblings(
        _ new: [Card], of cards: [Card], alongside chosen: [Card], dayStart: Date, calendar: Calendar
    ) -> [Card] {
        guard new.contains(where: { $0.siblingKey != nil }) else { return new }
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)!
        var seen = Set(chosen.compactMap(\.siblingKey))
        for card in cards where card.state != .new {
            let answeredThatDay = card.lastReview.map { $0 >= dayStart && $0 < dayEnd } ?? false
            if answeredThatDay || card.due < dayEnd, let key = card.siblingKey { seen.insert(key) }
        }
        return new.filter { card in card.siblingKey.map { seen.insert($0).inserted } ?? true }
    }

    /// Moves all but the first card of each cloze sentence to the end, so they aren't back to back.
    private static func siblingsLast(_ cards: [Card]) -> [Card] {
        var seen = Set<String>()
        var first: [Card] = []
        var rest: [Card] = []
        for card in cards {
            if let key = card.siblingKey, !seen.insert(key).inserted { rest.append(card) } else { first.append(card) }
        }
        return first + rest
    }

    /// Whether answering a card now is worth anything, for studying a notification's cards before it goes
    /// out. A card being learned has to wait: Right a minute after the last answer would count as its
    /// same-day check and send it days away.
    static func canStudyEarly(_ card: Card, now: Date = .now) -> Bool {
        switch card.state {
        case .learning, .relearning: card.due <= now
        case .new, .review: true
        }
    }

    /// Whether a card's last answer was Wrong, which said it comes back in the next notification.
    static func isPromisedNext(_ card: Card) -> Bool {
        card.state == .relearning || (card.state == .learning && card.step == 0)
    }

    /// Whether answering a card Right brings it back the same day, for a check a few hours later.
    static func comesBackToday(_ card: Card) -> Bool {
        card.state == .new || (card.state == .learning && card.step == 0)
    }

    /// New cards past what today's notifications have room for, up to the daily setting, for when you
    /// want to study more. Only for a session: notifications never add these.
    static func extraNewCards(from cards: [Card], dailyLimit: Int, context: ModelContext, now: Date = .now) -> [Card] {
        build(from: cards, newLimit: remainingNewCards(dailyLimit: dailyLimit, context: context, now: now), now: now)
            .filter { $0.state == .new }
    }

    /// Whether a card from a notification sent at `sentAt` is still waiting: not answered since, and
    /// still something to study today.
    static func isUnanswered(_ card: Card, sentAt: Date, now: Date = .now, calendar: Calendar = .current) -> Bool {
        if let lastReview = card.lastReview, lastReview >= sentAt { return false }
        let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        return card.state == .new || card.due < startOfTomorrow
    }

    /// Cards from today's notifications that went out but weren't answered. They stay part of today:
    /// Study now, "Today: N cards left" and the Today screen include them until they're done.
    static func missedToday(
        from cards: [Card], sent: [PlannedReminder] = ReminderScheduler.shared.sentSoFarToday,
        now: Date = .now, calendar: Calendar = .current
    ) -> Set<ObjectIdentifier> {
        // A card sent more than once counts from the latest time.
        var lastSent: [UUID: Date] = [:]
        for reminder in sent {
            for id in reminder.cardIDs { lastSent[id] = max(lastSent[id] ?? reminder.fireDate, reminder.fireDate) }
        }
        return Set(cards.filter { card in
            guard let sentAt = card.syncID.flatMap({ lastSent[$0] }) else { return false }
            return isUnanswered(card, sentAt: sentAt, now: now, calendar: calendar)
        }.map(ObjectIdentifier.init))
    }

    /// Cards worth reviewing at some point during the day starting at `dayStart`, in study order,
    /// each paired with the earliest time it should come up.
    static func reminderCandidates(
        from cards: [Card], dayStart: Date, newLimit: Int, calendar: Calendar = .current
    ) -> [(card: Card, availableAt: Date)] {
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)!
        var learning: [Card] = []
        var review: [Card] = []
        var new: [Card] = []
        for card in cards {
            switch card.state {
            case .learning, .relearning:
                if card.due < dayEnd { learning.append(card) }
            case .review:
                if card.due < dayEnd { review.append(card) }
            case .new:
                new.append(card)
            }
        }
        learning.sort { $0.due < $1.due }
        review = siblingsLast(review.sorted { $0.due < $1.due })
        new = withoutSiblings(new.sorted { $0.createdAt < $1.createdAt }, of: cards, alongside: [], dayStart: dayStart, calendar: calendar)
        return learning.map { ($0, max($0.due, dayStart)) }
            + review.map { ($0, dayStart) }
            + new.prefix(max(newLimit, 0)).map { ($0, dayStart) }
    }

    /// New cards the user has already started today, across all folders.
    static func newCardsStudiedToday(context: ModelContext, now: Date = .now, calendar: Calendar = .current) -> Int {
        let startOfDay = calendar.startOfDay(for: now)
        let newRaw = CardState.new.rawValue
        let descriptor = FetchDescriptor<ReviewLog>(
            predicate: #Predicate { $0.stateBeforeRaw == newRaw && $0.reviewedAt >= startOfDay }
        )
        return (try? context.fetchCount(descriptor)) ?? 0
    }

    /// Cards done today, as the Today screen's stops count them: once per notification, and once per
    /// stretch of studying in the app. A card that comes back for its check counts again.
    static func doneToday(
        context: ModelContext, sent: [PlannedReminder] = ReminderScheduler.shared.sentSoFarToday,
        now: Date = .now, calendar: Calendar = .current
    ) -> Int {
        let startOfDay = calendar.startOfDay(for: now)
        let logs = (try? context.fetch(FetchDescriptor<ReviewLog>(predicate: #Predicate { $0.reviewedAt >= startOfDay }))) ?? []
        let lastReviews = Dictionary(logs.compactMap { log in log.card?.syncID.map { ($0, log.reviewedAt) } }, uniquingKeysWith: max)
        let fromNotifications = sent.reduce(0) { count, reminder in
            count + reminder.cardIDs.count { lastReviews[$0].map { $0 >= reminder.fireDate } ?? false }
        }
        return fromNotifications + StudiedSession.sessions(from: logs, sent: sent).reduce(0) { $0 + $1.cards.count }
    }

    static func remainingNewCards(dailyLimit: Int, context: ModelContext, now: Date = .now) -> Int {
        max(dailyLimit - newCardsStudiedToday(context: context, now: now), 0)
    }

    /// New cards to bring in on a day: up to `remaining` (what's left of the daily setting), but only
    /// as many as that day's remaining reminders can carry after the cards already due. Each new card
    /// takes two places, since it comes back for a check a few hours after it's first seen, and must
    /// start early enough for that check to come before the day's last reminder. Cards already due can go
    /// after them, except those answered Wrong (see `ReminderPlanner.planDay`). The rest wait for a
    /// day with room. With reminders off there's no reminder limit.
    static func newCardsThatFit(
        remaining: Int, cards: [Card], dayStart: Date, now: Date, settings: ReminderSettings,
        alreadySent: Int = 0, calendar: Calendar = .current
    ) -> Int {
        guard settings.isEnabled else { return remaining }
        let capacity = ReminderPlanner.capacity(dayStart: dayStart, now: now, settings: settings, alreadySent: alreadySent, calendar: calendar)
        let startCapacity = ReminderPlanner.capacity(
            dayStart: dayStart, now: now, settings: settings, alreadySent: alreadySent,
            until: ReminderPlanner.latestNewCardStart(dayStart: dayStart, settings: settings, calendar: calendar) ?? dayStart,
            calendar: calendar
        )
        let alreadyDue = reminderCandidates(from: cards, dayStart: dayStart, newLimit: 0, calendar: calendar).map(\.card)
        let promised = alreadyDue.count { isPromisedNext($0) }
        return min(remaining, max(capacity - alreadyDue.count, 0) / 2, max(startCapacity - promised, 0))
    }

    /// How many times each card still comes up today, which Home's "Today: N cards left" and the folder
    /// badges add up. Cards reach you in notifications, so these are the cards in today's remaining ones
    /// (a new card is in two, see `ReminderPlanner.expectedDay`), plus those from earlier ones you didn't
    /// answer; a card due after the last one comes in tomorrow's first. With notifications off, every
    /// card due before midnight.
    static func leftToday(from cards: [Card], newLimit: Int, now: Date = .now) -> [ObjectIdentifier: Int] {
        let scheduler = ReminderScheduler.shared
        if ReminderSettings.load().isEnabled, scheduler.canSchedule {
            let planned = Dictionary(scheduler.upcomingToday.flatMap(\.cardIDs).map { ($0, 1) }, uniquingKeysWith: +)
            let missed = missedToday(from: cards, now: now)
            var left: [ObjectIdentifier: Int] = [:]
            for card in cards {
                let id = ObjectIdentifier(card)
                left[id] = card.syncID.flatMap { planned[$0] } ?? (missed.contains(id) ? 1 : nil)
            }
            return left
        }
        let dayStart = Calendar.current.startOfDay(for: now)
        return Dictionary(uniqueKeysWithValues: reminderCandidates(from: cards, dayStart: dayStart, newLimit: newLimit).map { (ObjectIdentifier($0.card), 1) })
    }

    /// How many cards a folder still brings today, from `leftToday`.
    static func count(_ left: [ObjectIdentifier: Int], in cards: [Card]) -> Int {
        cards.reduce(0) { $0 + (left[ObjectIdentifier($1)] ?? 0) }
    }

    /// Today's new cards, the same number everywhere: Home, Study now, and the reminder plan.
    static func newCardsForToday(dailyLimit: Int, context: ModelContext, now: Date = .now) -> Int {
        let remaining = remainingNewCards(dailyLimit: dailyLimit, context: context, now: now)
        let scheduler = ReminderScheduler.shared
        // Without permission to send reminders, they can't limit anything.
        guard scheduler.canSchedule else { return remaining }
        let cards = comingUp(context: context)
        let settings = ReminderSettings.load()
        let dayStart = Calendar.current.startOfDay(for: now)
        let fit = newCardsThatFit(
            remaining: remaining, cards: cards, dayStart: dayStart, now: now, settings: settings,
            alreadySent: scheduler.sentToday.count
        )
        return NewCardDay.current(
            scheduler.newCardDay, dayStart: dayStart,
            basis: NewCardDay.basis(settings: settings, dailyLimit: dailyLimit, cardCount: cards.count),
            started: newCardsStudiedToday(context: context, now: now), fit: fit
        ).limit(fit: fit, started: newCardsStudiedToday(context: context, now: now))
    }
}

/// How many new cards today has in all, decided by the day's first plan. Without this, each answer freed
/// a notification and the next plan gave it to another new card: "2 cards later today" stayed at 2
/// however many you did. Decided again only when the settings or the number of cards change.
nonisolated struct NewCardDay: Codable, Equatable {
    var dayStart: Date
    /// What the number was worked out from (settings and card count).
    var basis: String
    /// Today's new cards, including those already started.
    var total: Int

    static func basis(settings: ReminderSettings, dailyLimit: Int, cardCount: Int) -> String {
        [settings.startMinute, settings.endMinute, settings.maxPerDay, settings.cardsPerReminder, dailyLimit, cardCount]
            .map(String.init).joined(separator: "-")
    }

    /// The earlier decision if it still holds, or a new one.
    static func current(_ earlier: NewCardDay?, dayStart: Date, basis: String, started: Int, fit: Int) -> NewCardDay {
        if let earlier, earlier.dayStart == dayStart, earlier.basis == basis { return earlier }
        return NewCardDay(dayStart: dayStart, basis: basis, total: started + fit)
    }

    /// New cards still to start today: what's left of the day's total, if there's still room.
    func limit(fit: Int, started: Int) -> Int {
        min(fit, max(total - started, 0))
    }
}

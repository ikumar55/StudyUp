import Foundation

/// Decides when to send reminders during one day and which cards each one covers.
/// Pure logic so it can be tested without notifications or storage.
nonisolated enum ReminderPlanner {
    struct Candidate<ID: Hashable>: Equatable {
        var id: ID
        /// The earliest moment the card is worth reviewing (e.g. a learning step's due time).
        var availableAt: Date
        /// The latest reminder the card may go in, if any (a new card needs room for its same-day check).
        var latestAt: Date? = nil
        /// Answered Wrong, so it was promised for the next reminder: new cards never go ahead of it.
        var isPromisedNext = false
        /// Being learned, which puts it ahead of reviews and new cards in study order.
        var isLearning = false
        /// Answered Right, it comes back the same day for a check (a new card, or one last answered Wrong).
        var comesBack = false

        func fits(_ slot: Date) -> Bool {
            availableAt <= slot && latestAt.map { slot <= $0 } ?? true
        }
    }

    struct Reminder<ID: Hashable>: Equatable {
        var fireDate: Date
        /// Cards this reminder covers; the first one is shown in the notification.
        var cardIDs: [ID]
        /// Those that would be here for their same-day check, after an earlier reminder (`expectedDay` only).
        var returning: Set<ID> = []
    }

    /// Reminders won't be scheduled sooner than this after planning.
    static let minimumLeadTime: TimeInterval = 60

    /// The times reminders can go out on a day: `maxPerDay` fixed slots, each in the middle of its
    /// share of the active hours. Fixed, so replanning never moves a reminder or squeezes in extra ones.
    static func slots(dayStart: Date, settings: ReminderSettings, calendar: Calendar = .current) -> [Date] {
        guard settings.maxPerDay > 0, settings.endMinute > settings.startMinute else { return [] }
        let windowStart = ReminderSettings.time(settings.startMinute, on: dayStart, calendar: calendar)
        let windowEnd = ReminderSettings.time(settings.endMinute, on: dayStart, calendar: calendar)
        let spacing = windowEnd.timeIntervalSince(windowStart) / Double(settings.maxPerDay)
        return (0..<settings.maxPerDay).map { windowStart.addingTimeInterval(spacing * (Double($0) + 0.5)) }
    }

    /// How long after a new card is first answered Right it comes back for its same-day check.
    static let newCardCheckDelay: TimeInterval = FSRS.defaultLearningSteps.dropFirst().first ?? 0

    /// The last reminder a new card can start in, leaving a later one for its same-day check.
    static func latestNewCardStart(dayStart: Date, settings: ReminderSettings, calendar: Calendar = .current) -> Date? {
        slots(dayStart: dayStart, settings: settings, calendar: calendar).last?.addingTimeInterval(-newCardCheckDelay)
    }

    /// How many cards the day's reminders still ahead of `now` (and no later than `until`) can carry, all told.
    static func capacity(
        dayStart: Date, now: Date, settings: ReminderSettings, alreadySent: Int = 0, until: Date? = nil,
        calendar: Calendar = .current
    ) -> Int {
        guard settings.isEnabled else { return 0 }
        let earliest = now.addingTimeInterval(minimumLeadTime)
        let slotsLeft = slots(dayStart: dayStart, settings: settings, calendar: calendar)
            .filter { slot in slot >= earliest && until.map { slot <= $0 } ?? true }.count
        return max(min(slotsLeft, settings.maxPerDay - alreadySent), 0) * max(settings.cardsPerReminder, 0)
    }

    /// Picks which of the day's slots still ahead of `now` get a reminder, and the cards for each.
    /// - Parameters:
    ///   - candidates: Cards in study order; each card is covered by at most one reminder.
    ///   - alreadySent: Reminders that already went out that day; they count toward `maxPerDay`.
    ///   - planned: The day's times from the last plan. They're kept, so replanning (which happens every
    ///     time the app opens) never pushes the next reminder later.
    static func planDay<ID>(
        candidates: [Candidate<ID>], dayStart: Date, now: Date, settings: ReminderSettings,
        alreadySent: Int = 0, planned: [Date] = [], calendar: Calendar = .current
    ) -> [Reminder<ID>] {
        guard settings.isEnabled, !candidates.isEmpty, settings.cardsPerReminder > 0 else { return [] }
        let earliest = now.addingTimeInterval(minimumLeadTime)
        let slots = slots(dayStart: dayStart, settings: settings, calendar: calendar).filter { $0 >= earliest }
        let needed = (candidates.count + settings.cardsPerReminder - 1) / settings.cardsPerReminder
        let count = min(slots.count, settings.maxPerDay - alreadySent, needed)
        guard count > 0 else { return [] }
        // New cards come back for a check hours later, so places are kept for those at the end of the day:
        // the cards known now go in the earlier ones.
        let places = candidates.count + candidates.count { $0.latestAt != nil }
        let spread = min(slots.count, settings.maxPerDay - alreadySent, (places + settings.cardsPerReminder - 1) / settings.cardsPerReminder)
        let targets = targets(count: count, of: spread, slots: slots, planned: planned)

        var used = Set<ID>()
        var reminders: [Reminder<ID>] = []
        var nextSlot = 0
        for index in 0..<count {
            let unused = candidates.filter { !used.contains($0.id) }
            // Aim for the times already planned, or the first slot and an even spread after it...
            var target = max(targets[index], nextSlot)
            // ...keeping the ones for cards with a latest time (new cards, which come last in study order
            // and so fill the last reminders) early enough for each to get a slot in time...
            let limited = nextSlot < slots.count ? unused.filter { $0.latestAt.map { slots[nextSlot] <= $0 } ?? false } : []
            if let latest = limited.compactMap(\.latestAt).min(), let lastFit = slots.lastIndex(where: { $0 <= latest }) {
                let limitedReminders = (limited.count + settings.cardsPerReminder - 1) / settings.cardsPerReminder
                let isLimited = limitedReminders >= count - index
                target = min(target, max(lastFit - limitedReminders + (isLimited ? 1 : 0), nextSlot))
            }
            // ...but if nothing is ready by then (e.g. a card being learned), use the first slot after it is.
            guard target < slots.count,
                  let slot = (target..<slots.count).first(where: { slot in unused.contains { $0.fits(slots[slot]) } })
            else { break }
            // Study order, except that new cards go first when the reminders after this one couldn't carry
            // them all in time. A check can come a bit later; a new card would have to wait for tomorrow.
            // Cards answered Wrong still go before those: their button said "next notification".
            let fitting = unused.filter { $0.fits(slots[slot]) }
            let urgent = fitting.filter { $0.latestAt != nil }
            let laterInTime = targets[(index + 1)...].count { target in
                target > slot && urgent.contains { $0.fits(slots[target]) }
            }
            let mustGoNow = urgent.prefix(max(urgent.count - laterInTime * settings.cardsPerReminder, 0))
            let promised = fitting.filter(\.isPromisedNext)
            let others = fitting.filter { card in !card.isPromisedNext && !mustGoNow.contains { $0.id == card.id } }
            let chosen = Set((promised + mustGoNow + others).prefix(settings.cardsPerReminder).map(\.id))
            let cardIDs = fitting.map(\.id).filter(chosen.contains)
            used.formUnion(cardIDs)
            reminders.append(Reminder(fireDate: slots[slot], cardIDs: cardIDs))
            nextSlot = slot + 1
        }
        return reminders
    }

    /// How long after a reminder its card is taken to be answered, when working out the day ahead.
    static let typicalAnswerDelay: TimeInterval = 10 * 60

    /// The whole day as it should go: `planDay`'s reminders, plus the ones that will bring new cards back
    /// for their same-day check. Those can't be scheduled until the card is answered. Goes through the day
    /// one reminder at a time, answering Right and planning again just as the app does, so what's shown
    /// stays the same as you go. Takes the same arguments as `planDay`.
    static func expectedDay<ID>(
        candidates: [Candidate<ID>], dayStart: Date, now: Date, settings: ReminderSettings,
        alreadySent: Int = 0, planned: [Date] = [], calendar: Calendar = .current
    ) -> [Reminder<ID>] {
        var cards = candidates, now = now, planned = planned
        var returned = Set<ID>()
        var day: [Reminder<ID>] = []
        while true {
            let plan = planDay(
                candidates: cards, dayStart: dayStart, now: now, settings: settings,
                alreadySent: alreadySent + day.count, planned: planned, calendar: calendar
            )
            guard var next = plan.first else { return day }
            planned = plan.map(\.fireDate)
            next.returning = returned.intersection(next.cardIDs)
            day.append(next)
            now = next.fireDate
            for id in next.cardIDs {
                guard let index = cards.firstIndex(where: { $0.id == id }) else { continue }
                guard cards.remove(at: index).comesBack else { continue }
                returned.insert(id)
                let due = next.fireDate.addingTimeInterval(typicalAnswerDelay + newCardCheckDelay)
                cards.insert(Candidate(id: id, availableAt: due, isLearning: true), at: cards.count { $0.isLearning })
            }
        }
    }

    /// Which of `slots` to aim for, in order. Without an earlier plan: the first `count` of `spread` times
    /// spread evenly from the first slot, so a day with only a few cards starts in the morning.
    /// With one: the same times, dropping the last ones if fewer are needed, and adding any extra ones in
    /// the widest gaps.
    private static func targets(count: Int, of spread: Int, slots: [Date], planned: [Date]) -> [Int] {
        var chosen = Array(slots.indices.filter { planned.contains(slots[$0]) }.prefix(count))
        guard !chosen.isEmpty else {
            return (0..<count).map { $0 * slots.count / max(spread, count) }
        }
        while chosen.count < count {
            let gap = { (slot: Int) in chosen.map { abs($0 - slot) }.min() ?? 0 }
            guard let widest = slots.indices.max(by: { gap($0) < gap($1) }) else { break }
            chosen.append(widest)
        }
        return chosen.sorted()
    }
}

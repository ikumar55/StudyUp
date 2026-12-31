import Foundation
import Testing
@testable import StudyUp

struct ReminderPlannerTests {
    typealias Candidate = ReminderPlanner.Candidate<Int>

    /// Midnight, 2027-01-15, in Los Angeles. Slots for the default settings fall at
    /// 9:45, 11:15, 12:45, 14:15, 15:45, 17:15, 18:45 and 20:15.
    let dayStart = Date(timeIntervalSince1970: 1_800_000_000)
    let settings = ReminderSettings()  // 9:00–21:00, up to 8 a day, 3 cards each
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }()

    private func at(_ hour: Double) -> Date {
        dayStart.addingTimeInterval(hour * 3600)
    }

    private func readyCards(_ count: Int, at time: Date? = nil) -> [Candidate] {
        (0..<count).map { Candidate(id: $0, availableAt: time ?? dayStart) }
    }

    private func plan(
        _ candidates: [Candidate], now: Date? = nil, settings: ReminderSettings? = nil, alreadySent: Int = 0,
        planned: [Date] = []
    ) -> [ReminderPlanner.Reminder<Int>] {
        ReminderPlanner.planDay(
            candidates: candidates, dayStart: dayStart, now: now ?? dayStart, settings: settings ?? self.settings,
            alreadySent: alreadySent, planned: planned, calendar: calendar
        )
    }

    @Test func nothingDueMeansNoReminders() {
        #expect(plan([]).isEmpty)
    }

    @Test func disabledMeansNoReminders() {
        var off = settings
        off.isEnabled = false
        #expect(plan(readyCards(10), settings: off).isEmpty)
    }

    @Test func manyCardsUseEveryReminderEvenlyAcrossTheWindow() {
        let plan = plan(readyCards(30))
        #expect(plan.count == 8)
        #expect(plan.allSatisfy { $0.cardIDs.count == 3 })
        #expect(plan.first?.fireDate == at(9.75))
        #expect(plan.last?.fireDate == at(20.25))
        #expect(Set(plan.flatMap(\.cardIDs)).count == 24)
    }

    @Test func fewCardsMeanFewerRemindersSpreadOut() {
        let plan = plan(readyCards(4))
        #expect(plan.map(\.cardIDs) == [[0, 1, 2], [3]])
        #expect(plan.map(\.fireDate) == [at(9.75), at(15.75)])
    }

    /// A single notification used to land mid-afternoon.
    @Test(arguments: 1...24)
    func theFirstReminderIsAlwaysTheDaysFirstTime(cardCount: Int) {
        #expect(plan(readyCards(cardCount)).first?.fireDate == at(9.75))
        #expect(plan(readyCards(cardCount), now: at(12)).first?.fireDate == at(12.75))
    }

    @Test func aLightDaysCardsComeBackForTheirSameDayCheck() {
        #expect(plan(readyCards(1)).map(\.fireDate) == [at(9.75)])
        // Answered Right at 9:47, so it's due three hours later, with nothing else planned.
        #expect(plan(readyCards(1, at: at(12.8)), now: at(9.8), alreadySent: 1).map(\.fireDate) == [at(14.25)])
    }

    @Test func partOfTheDayGoneMeansOnlyTheSlotsLeft() {
        let now = at(15)
        let plan = plan(readyCards(30), now: now)
        #expect(plan.map(\.fireDate) == [at(15.75), at(17.25), at(18.75), at(20.25)])
    }

    @Test func remindersAlreadySentCountTowardTheDailyMaximum() {
        let plan = plan(readyCards(30), now: at(12), alreadySent: 6)
        #expect(plan.count == 2)
        #expect(self.plan(readyCards(30), now: at(12), alreadySent: 8).isEmpty)
    }

    /// The bug this guards against: each replan (after every answer) treated the rest of the day
    /// as a fresh day, so "up to 8" became 16 or more, bunched up in the evening.
    @Test func answeringEachReminderAndReplanningNeverExceedsTheDailyMaximum() {
        var cards = readyCards(40)
        var sent: [Date] = []
        var now = dayStart
        while let next = plan(cards, now: now, alreadySent: sent.count).first {
            sent.append(next.fireDate)
            cards.removeAll { next.cardIDs.contains($0.id) }
            now = next.fireDate.addingTimeInterval(2 * 60)
        }
        #expect(sent == [9.75, 11.25, 12.75, 14.25, 15.75, 17.25, 18.75, 20.25].map(at))
    }

    @Test func replanningKeepsTheSameTimes() {
        let before = plan(readyCards(30)).dropFirst().map(\.fireDate)
        let after = plan(readyCards(30), now: at(10), alreadySent: 1).map(\.fireDate)
        #expect(after == Array(before))
    }

    /// The bug this guards against: on a light day, each time the app opened it spread the reminders over
    /// the slots left, so the next one slid from 12:45 to 2:15, 3:45, 5:15…
    @Test(arguments: [1, 2, 4, 6, 9])
    func openingTheAppNeverPushesTheNextReminderLater(cardCount: Int) throws {
        let cards = readyCards(cardCount)
        var times = plan(cards).map(\.fireDate)
        let first = try #require(times.first)
        var now = dayStart
        while now < first.addingTimeInterval(-5 * 60) {
            now += 5 * 60
            let replanned = plan(cards, now: now, planned: times).map(\.fireDate)
            #expect(replanned == times)
            times = replanned
        }
    }

    @Test func fewerCardsDropTheLastRemindersAndKeepTheNext() {
        let before = plan(readyCards(9)).map(\.fireDate)
        #expect(plan(readyCards(4), now: at(9), planned: before).map(\.fireDate) == Array(before.prefix(2)))
    }

    @Test func moreCardsAddRemindersInTheWidestGaps() {
        let plan = plan(readyCards(9), now: at(10), planned: [at(12.75), at(18.75)])
        #expect(plan.map(\.fireDate) == [at(12.75), at(15.75), at(18.75)])
    }

    @Test func aPlannedTimeWithNothingReadyMovesToWhenACardIs() {
        #expect(plan(readyCards(1, at: at(14)), now: at(11), planned: [at(12.75)]).map(\.fireDate) == [at(14.25)])
    }

    @Test func timesFromOtherSettingsAreIgnored() {
        #expect(plan(readyCards(4), planned: [at(10), at(11)]).map(\.fireDate) == [at(9.75), at(15.75)])
    }

    @Test func afterActiveHoursMeansNoReminders() {
        #expect(plan(readyCards(5), now: at(22)).isEmpty)
    }

    @Test func aCardReadyLaterGoesInTheNextReminderAfterIt() {
        #expect(plan(readyCards(1, at: at(19))).map(\.fireDate) == [at(20.25)])
    }

    @Test func cardReadyAfterTheLastReminderIsSkipped() {
        #expect(plan(readyCards(1, at: at(20.5))).isEmpty)
    }

    @Test func respectsCardsPerReminder() {
        var single = settings
        single.cardsPerReminder = 1
        let plan = plan(readyCards(5), settings: single)
        #expect(plan.count == 5)
        #expect(plan.map(\.cardIDs) == [[0], [1], [2], [3], [4]])
    }

    @Test(arguments: [(2026, 11, 1), (2027, 3, 14)])
    func activeHoursKeepTheirClockTimesWhenTheClocksChange(year: Int, month: Int, day: Int) {
        let dayStart = calendar.date(from: DateComponents(year: year, month: month, day: day))!
        let slots = ReminderPlanner.slots(dayStart: dayStart, settings: settings, calendar: calendar)
        let times = slots.map { calendar.dateComponents([.hour, .minute], from: $0) }
        #expect(times.first?.hour == 9 && times.first?.minute == 45)
        #expect(times.last?.hour == 20 && times.last?.minute == 15)
        #expect(settings.lastReminder(on: dayStart.addingTimeInterval(12 * 3600), calendar: calendar) == slots.last)
    }

    // MARK: New cards need room for their same-day check

    private func newCards(_ count: Int, from first: Int = 100) -> [Candidate] {
        let latest = ReminderPlanner.latestNewCardStart(dayStart: dayStart, settings: settings, calendar: calendar)
        return (first..<first + count).map { Candidate(id: $0, availableAt: dayStart, latestAt: latest) }
    }

    @Test func newCardsStartNoLaterThanThreeHoursBeforeTheLastReminder() {
        #expect(ReminderPlanner.latestNewCardStart(dayStart: dayStart, settings: settings, calendar: calendar) == at(17.25))
    }

    /// The later notifications are kept for the new cards' checks.
    @Test func newCardsAreSpreadOnlyAsLateAsTheirChecksAllow() {
        var single = settings
        single.cardsPerReminder = 1
        let plan = plan(readyCards(2) + newCards(3), settings: single)
        #expect(plan.map(\.cardIDs) == [[0], [1], [100], [101], [102]])
        #expect(plan.map(\.fireDate) == [at(9.75), at(11.25), at(12.75), at(14.25), at(15.75)])
    }

    @Test func aNewCardTooLateForItsCheckWaitsForTomorrow() {
        #expect(plan(newCards(1), now: at(17.5)).isEmpty)
        #expect(plan(readyCards(1) + newCards(1), now: at(17.5)).map(\.cardIDs) == [[0]])
    }

    /// The bug this guards against (10 a day, 1 card each): the morning planned 4 new cards, but the first
    /// ones' checks took the later notifications and pushed the others past the cutoff, so 2 a day started.
    /// Its button said "next notification", even when new cards are running out of time to start.
    @Test func aCardAnsweredWrongGoesBeforeNewCards() {
        var ten = settings
        ten.maxPerDay = 10
        ten.cardsPerReminder = 1
        // 3:28 PM: only 3:36 and 4:48 are early enough for new cards to start.
        let latest = ReminderPlanner.latestNewCardStart(dayStart: dayStart, settings: ten, calendar: calendar)
        let new = (100..<102).map { Candidate(id: $0, availableAt: dayStart, latestAt: latest) }
        let wrong = Candidate(id: 1, availableAt: at(15.5), isPromisedNext: true)
        #expect(plan([wrong] + new, now: at(15.47), settings: ten).first?.cardIDs == [1])
        let check = Candidate(id: 2, availableAt: at(15.5))
        #expect(plan([check] + new, now: at(15.47), settings: ten).first?.cardIDs == [100], "a same-day check can wait")
    }

    @Test func everyPlannedNewCardStartsEvenAsChecksComeBack() {
        var ten = settings
        ten.maxPerDay = 10
        ten.cardsPerReminder = 1
        let latest = ReminderPlanner.latestNewCardStart(dayStart: dayStart, settings: ten, calendar: calendar)
        var cards = readyCards(1) + (100..<104).map { Candidate(id: $0, availableAt: dayStart, latestAt: latest) }
        var planned: [Date] = [], sent: [Int] = [], now = dayStart
        while true {
            let plan = plan(cards, now: now, settings: ten, alreadySent: sent.count, planned: planned)
            guard let next = plan.first else { break }
            planned = plan.map(\.fireDate)
            let id = next.cardIDs[0]
            now = next.fireDate.addingTimeInterval(5 * 60)
            cards.removeAll { $0.id == id }
            // Answered Right: it's back in three hours the first time, and done the second.
            if !sent.contains(id) { cards.insert(Candidate(id: id, availableAt: now.addingTimeInterval(3 * 3600)), at: 0) }
            sent.append(id)
        }
        #expect(Set(sent).isSuperset(of: 100..<104))
        #expect(sent.count == 10)
    }

    /// 10 a day, 1 card each, 1 card due and 4 new ones: the day shows every notification, with each new
    /// card in two, and stays the same as the cards are answered Right.
    @Test func expectedDayIncludesChecksAndHoldsAsYouAnswer() {
        var ten = settings
        ten.maxPerDay = 10
        ten.cardsPerReminder = 1
        let latest = ReminderPlanner.latestNewCardStart(dayStart: dayStart, settings: ten, calendar: calendar)
        var cards = readyCards(1) + (100..<104).map { Candidate(id: $0, availableAt: dayStart, latestAt: latest, comesBack: true) }
        let expected = { (cards: [Candidate], now: Date, sent: Int, planned: [Date]) in
            ReminderPlanner.expectedDay(
                candidates: cards, dayStart: dayStart, now: now, settings: ten,
                alreadySent: sent, planned: planned, calendar: calendar
            )
        }
        let morning = expected(cards, dayStart, 0, [])
        #expect(morning.flatMap(\.cardIDs).sorted() == [0, 100, 100, 101, 101, 102, 102, 103, 103])
        #expect(morning.flatMap(\.returning).sorted() == [100, 101, 102, 103])

        var planned: [Date] = []
        for (index, reminder) in morning.enumerated() {
            let now = index == 0 ? dayStart : morning[index - 1].fireDate.addingTimeInterval(5 * 60)
            let rest = expected(cards, now, index, planned)
            #expect(rest.map(\.cardIDs) == morning[index...].map(\.cardIDs))
            #expect(rest.map(\.fireDate) == morning[index...].map(\.fireDate))
            planned = plan(cards, now: now, settings: ten, alreadySent: index, planned: planned).map(\.fireDate)
            let card = cards.remove(at: cards.firstIndex { $0.id == reminder.cardIDs[0] }!)
            if card.comesBack {
                let due = reminder.fireDate.addingTimeInterval(5 * 60 + 3 * 3600)
                cards.insert(Candidate(id: card.id, availableAt: due, isLearning: true), at: cards.count { $0.isLearning })
            }
        }
    }
}

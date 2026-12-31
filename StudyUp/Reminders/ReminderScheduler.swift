import Foundation
import Observation
import SwiftData
import UIKit
import UserNotifications

/// One planned reminder: when it goes off and the cards it covers (by sync id).
nonisolated struct PlannedReminder: Codable, Equatable, Identifiable, Sendable {
    var fireDate: Date
    var cardIDs: [UUID]
    /// Those expected back for a same-day check, once an earlier reminder's card is answered.
    var returning: [UUID]?
    var id: Date { fireDate }
}

/// Keeps the pending study-reminder notifications in sync with what's due.
/// iOS can't wake the app on demand, so reminders are planned several days ahead
/// (assuming nothing is reviewed in between) and replanned whenever the app runs.
@Observable
final class ReminderScheduler {
    static let shared = ReminderScheduler()

    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    /// Every pending planned reminder, on any day. Kept so that reminders which go off while the
    /// app isn't running still count as sent.
    private var scheduled: [PlannedReminder] = []
    /// Today as it should go, including the reminders that bring new cards back for their check, which
    /// are only scheduled once the card is answered (`ReminderPlanner.expectedDay`).
    private var expected: [PlannedReminder] = []
    /// Today's reminders that have already gone out.
    private(set) var sentToday: [PlannedReminder] = []

    /// Times that have passed are left out even before the next replan moves them to `sentToday`.
    var nextReminderDate: Date? { scheduled.first { $0.fireDate > .now }?.fireDate }
    /// Today's reminders still to come, as the day should go.
    var upcomingToday: [PlannedReminder] {
        expected.filter { $0.fireDate > .now && Calendar.current.isDateInToday($0.fireDate) }
    }
    /// Today's reminders that have gone out, including any since the last replan.
    var sentSoFarToday: [PlannedReminder] {
        sentToday + scheduled.filter { $0.fireDate <= .now && Calendar.current.isDateInToday($0.fireDate) }
    }
    /// Today's number of new cards, as decided by the day's first plan.
    private(set) var newCardDay: NewCardDay?
    private let defaults = UserDefaults.standard
    private enum Key {
        static let scheduled = "reminders.scheduled"
        static let expected = "reminders.expected"
        /// Before 2026-10-26 only today's planned reminders were kept, under this key.
        static let upcomingToday = "reminders.upcomingToday"
        static let sentToday = "reminders.sentToday"
        static let newCardDay = "reminders.newCardDay"
    }

    init() {
        scheduled = load(defaults.object(forKey: Key.scheduled) == nil ? Key.upcomingToday : Key.scheduled)
        expected = defaults.object(forKey: Key.expected) == nil ? scheduled : load(Key.expected)
        sentToday = load(Key.sentToday)
        newCardDay = defaults.data(forKey: Key.newCardDay).flatMap { try? JSONDecoder().decode(NewCardDay.self, from: $0) }
        recordSentReminders(now: .now)
    }

    private let center = UNUserNotificationCenter.current()
    /// iOS keeps at most 64 pending notifications per app; leave room for a test reminder and the
    /// expiry warning.
    private static let pendingBudget = 62
    /// How many of those are kept for the one-a-day notices after the normal days.
    private static let waitingReserve = 10
    private static let maxDaysAhead = 36
    /// Starts with the planned prefix, so a new plan replaces notices too.
    private static let noticeIdentifierPrefix = "reminder-notice-"
    private static let plannedIdentifierPrefix = "reminder-"
    private var pendingUpdate: Task<Void, Never>?
    private var delayedUpdate: Task<Void, Never>?

    var canSchedule: Bool {
        [.authorized, .provisional, .ephemeral].contains(authorizationStatus)
    }

    func refreshAuthorizationStatus() async {
        authorizationStatus = await center.notificationSettings().authorizationStatus
    }

    func requestAuthorization() async {
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
        await refreshAuthorizationStatus()
    }

    /// Replaces all pending reminders with a fresh plan. Updates run one at a time, in order.
    @discardableResult
    func reschedule(context: ModelContext, now: Date = .now) -> Task<Void, Never> {
        delayedUpdate?.cancel()
        try? context.save()
        // Before planning, so today's plan knows how many reminders have gone out.
        recordSentReminders(now: now)
        let settings = ReminderSettings.load()
        let planned = settings.isEnabled ? plan(context: context, settings: settings, now: now) : Plan()
        let previous = pendingUpdate
        let update = Task {
            await previous?.value
            await refreshAuthorizationStatus()
            // Only replace planned reminders; a test reminder must survive a replan.
            let plannedIDs = await center.pendingNotificationRequests()
                .map(\.identifier)
                .filter { $0.hasPrefix(Self.plannedIdentifierPrefix) }
            center.removePendingNotificationRequests(withIdentifiers: plannedIDs)
            await removeStaleDeliveredReminders(context: context)
            recordSentReminders(now: now)
            guard canSchedule else {
                setScheduled([])
                setExpected([])
                return
            }
            for request in planned.requests {
                try? await center.add(request)
            }
            setScheduled(planned.reminders)
            setExpected(planned.expected)
        }
        pendingUpdate = update
        return update
    }

    /// Replans a few seconds from now, so a quick run of grades in a session replans once.
    func rescheduleSoon(context: ModelContext) {
        delayedUpdate?.cancel()
        delayedUpdate = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            reschedule(context: context)
        }
    }

    /// Sends a reminder for the next due card (or any card) in 5 seconds. Returns false if there are no cards.
    func sendTestReminder(context: ModelContext) async -> Bool {
        if authorizationStatus == .notDetermined { await requestAuthorization() }
        guard canSchedule else { return false }
        let cards = (try? context.fetch(FetchDescriptor<Card>())) ?? []
        guard let card = StudyQueue.build(from: StudyQueue.comingUp(context: context), newLimit: .max).first ?? cards.first
        else { return false }
        try? context.save()
        let fireDate = Date.now.addingTimeInterval(5)
        let request = UNNotificationRequest(
            identifier: "test-reminder-\(Int(fireDate.timeIntervalSince1970))",
            content: content(for: card, cardIDs: card.syncID.map { [$0] } ?? [], at: fireDate, fsrs: currentFSRS()),
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 5, repeats: false)
        )
        try? await center.add(request)
        return true
    }

    // MARK: - Planning

    private struct Plan {
        var requests: [UNNotificationRequest] = []
        var reminders: [PlannedReminder] = []
        /// Today only.
        var expected: [PlannedReminder] = []
    }

    /// Normal days first, then one notification a day (`Notice.waiting`) for as long as there's room.
    private func plan(context: ModelContext, settings: ReminderSettings, now: Date) -> Plan {
        let cards = StudyQueue.comingUp(context: context)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let newCardsPerDay = StudySettings.newCardsPerDay()
        let fsrs = currentFSRS()
        let expiry = AppExpiry.date
        var plan = Plan()

        for offset in 0..<Self.maxDaysAhead where plan.requests.count < Self.pendingBudget {
            let dayStart = calendar.date(byAdding: .day, value: offset, to: today)!
            guard let firstSlot = ReminderPlanner.slots(dayStart: dayStart, settings: settings, calendar: calendar).first else { break }
            let isExpired = expiry.map { $0 <= firstSlot } ?? false

            guard offset < Notice.normalDays, !isExpired else {
                let hasCards = !StudyQueue.reminderCandidates(from: cards, dayStart: dayStart, newLimit: newCardsPerDay, calendar: calendar).isEmpty
                if hasCards, firstSlot > now { plan.requests.append(request(for: .waiting(at: firstSlot, isExpired: isExpired))) }
                continue
            }

            // Today and tomorrow get all they need. The days after share what's left of the budget, which
            // only matters at 9 or more a day: they're planned again as soon as anything is answered.
            let left = Self.pendingBudget - Self.waitingReserve - plan.reminders.count
            let room = offset < 2 ? left : left / (Notice.normalDays - offset)
            var day = planDay(dayStart, isToday: offset == 0, cards: cards, newCardsPerDay: newCardsPerDay, settings: settings, context: context, now: now)
            if offset == 0 { plan.expected = day.expected.filter { reminder in expiry.map { reminder.fireDate < $0 } ?? true } }
            if day.reminders.count > room {
                var fewer = settings
                fewer.maxPerDay = room
                day = planDay(dayStart, isToday: offset == 0, cards: cards, newCardsPerDay: newCardsPerDay, settings: fewer, context: context, now: now)
            }
            // The answer buttons don't work once the install has run out.
            for (fireDate, cards) in day.reminders where expiry.map({ fireDate < $0 }) ?? true {
                let cardIDs = cards.compactMap(\.syncID)
                // Unique per fire time, so a new plan never replaces a reminder already showing.
                plan.requests.append(UNNotificationRequest(
                    identifier: "\(Self.plannedIdentifierPrefix)\(Int(fireDate.timeIntervalSince1970))",
                    content: content(for: cards[0], cardIDs: cardIDs, at: fireDate, fsrs: fsrs), trigger: trigger(at: fireDate)
                ))
                plan.reminders.append(PlannedReminder(fireDate: fireDate, cardIDs: cardIDs))
            }
        }
        // On top of the budget, which leaves room for it.
        if let expiry, let warning = Notice.expiry(at: expiry, now: now, settings: settings) {
            plan.requests.append(request(for: warning))
        }
        return plan
    }

    /// One day's reminders and the cards in each, and for today how the whole day should go.
    private func planDay(
        _ dayStart: Date, isToday: Bool, cards: [Card], newCardsPerDay: Int, settings: ReminderSettings,
        context: ModelContext, now: Date
    ) -> (reminders: [(fireDate: Date, cards: [Card])], expected: [PlannedReminder]) {
        let calendar = Calendar.current
        // Only as many new cards as the day's reminders have room for; the rest wait.
        var newLimit = StudyQueue.newCardsThatFit(
            remaining: isToday ? StudyQueue.remainingNewCards(dailyLimit: newCardsPerDay, context: context, now: now) : newCardsPerDay,
            cards: cards, dayStart: dayStart, now: now, settings: settings,
            alreadySent: isToday ? sentToday.count : 0, calendar: calendar
        )
        if isToday {
            // Today's number stays as first decided, so answering a card doesn't bring in another.
            let started = StudyQueue.newCardsStudiedToday(context: context, now: now)
            let decided = NewCardDay.current(
                newCardDay, dayStart: dayStart,
                basis: NewCardDay.basis(settings: settings, dailyLimit: newCardsPerDay, cardCount: cards.count),
                started: started, fit: newLimit
            )
            if decided != newCardDay {
                newCardDay = decided
                defaults.set(try? JSONEncoder().encode(decided), forKey: Key.newCardDay)
            }
            newLimit = decided.limit(fit: newLimit, started: started)
        }

        let ordered = StudyQueue.reminderCandidates(from: cards, dayStart: dayStart, newLimit: newLimit, calendar: calendar)
        let latestNewCardStart = ReminderPlanner.latestNewCardStart(dayStart: dayStart, settings: settings, calendar: calendar)
        let candidates = ordered.indices.map {
            ReminderPlanner.Candidate(
                id: $0, availableAt: ordered[$0].availableAt,
                latestAt: ordered[$0].card.state == .new ? latestNewCardStart : nil,
                isPromisedNext: StudyQueue.isPromisedNext(ordered[$0].card),
                isLearning: [.learning, .relearning].contains(ordered[$0].card.state),
                comesBack: StudyQueue.comesBackToday(ordered[$0].card)
            )
        }
        let alreadySent = isToday ? sentToday.count : 0
        let planned = isToday ? scheduled.map(\.fireDate) : []
        let reminders = ReminderPlanner.planDay(
            candidates: candidates, dayStart: dayStart, now: now, settings: settings,
            alreadySent: alreadySent, planned: planned, calendar: calendar
        ).map { (fireDate: $0.fireDate, cards: $0.cardIDs.map { ordered[$0].card }) }
        guard isToday else { return (reminders, []) }
        let expected = ReminderPlanner.expectedDay(
            candidates: candidates, dayStart: dayStart, now: now, settings: settings,
            alreadySent: alreadySent, planned: planned, calendar: calendar
        ).map { reminder in
            PlannedReminder(
                fireDate: reminder.fireDate, cardIDs: reminder.cardIDs.compactMap { ordered[$0].card.syncID },
                returning: reminder.returning.compactMap { ordered[$0].card.syncID }
            )
        }
        return (reminders, expected)
    }

    private func trigger(at date: Date) -> UNCalendarNotificationTrigger {
        let components = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
    }

    private func request(for notice: Notice) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.body
        content.sound = .default
        return UNNotificationRequest(identifier: Self.noticeIdentifierPrefix + notice.id, content: content, trigger: trigger(at: notice.fireDate))
    }

    /// - Parameter cardIDs: Every card the reminder covers; the first is the one it shows.
    private func content(for card: Card, cardIDs: [UUID], at fireDate: Date, fsrs: FSRS) -> UNNotificationContent {
        let extraCards = max(cardIDs.count - 1, 0)
        let content = UNMutableNotificationContent()
        content.title = card.folder?.path ?? "StudyUp"
        content.body = PlainText.from(markdown: ImageStore.replacingReferences(in: card.front))
        if extraCards > 0 {
            content.subtitle = "+ \(extraCards) more \(extraCards == 1 ? "card" : "cards")"
        }
        content.sound = .default
        content.threadIdentifier = "study"
        content.categoryIdentifier = ReminderPayload.categoryIdentifier
        // Intervals as of the fire time; any change to the card triggers a replan anyway.
        let previews = fsrs.preview(card.schedule, now: fireDate)
        let intervals = GradeAction.ratings.map { rating, _ in
            previews[rating].map {
                DueText.next($0.due, from: fireDate, rating: rating, lastReminder: ReminderSettings.load().lastReminder(on: fireDate))
            } ?? ""
        }
        content.userInfo = ReminderPayload.userInfo(for: card, path: content.title, intervals: intervals, cardIDs: cardIDs)
        content.attachments = attachments(for: card)
        return content
    }

    /// The card's first few images, for the banner and the long-press view. Question images show as
    /// the banner's thumbnail; answer images stay hidden until Show Answer in the expanded reminder.
    private func attachments(for card: Card) -> [UNNotificationAttachment] {
        let question = ImageStore.references(in: card.front).map { (id: $0, isAnswer: false) }
        let answer = ImageStore.references(in: card.back).map { (id: $0, isAnswer: true) }
        return (question + answer).prefix(3).compactMap { image in
            // iOS moves attachment files into its own store, so each reminder gets its own copy.
            guard let source = notificationImage(for: image.id) else { return nil }
            let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jpg")
            guard (try? FileManager.default.copyItem(at: source, to: copy)) != nil else { return nil }
            return try? UNNotificationAttachment(
                identifier: "\(image.isAnswer ? "answer" : "question")-\(image.id.uuidString)",
                url: copy,
                options: [UNNotificationAttachmentOptionsThumbnailHiddenKey: image.isAnswer]
            )
        }
    }

    /// A JPEG version of an image sized for notifications, made once and cached, since reminders
    /// are replanned often and notifications don't accept WebP.
    private func notificationImage(for id: UUID) -> URL? {
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appending(path: "NotificationImages", directoryHint: .isDirectory)
        let cached = cache.appending(path: "\(id.uuidString.lowercased()).jpg")
        if FileManager.default.fileExists(atPath: cached.path) { return cached }
        guard let url = ImageStore.shared.url(for: id), let image = UIImage(contentsOfFile: url.path) else { return nil }
        let scale = min(1, 1200 / max(image.size.width, image.size.height))
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let data = resized.jpegData(compressionQuality: 0.8) else { return nil }
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        return (try? data.write(to: cached, options: .atomic)) == nil ? nil : cached
    }

    // MARK: - Today's reminders

    /// Moves reminders whose time has passed from "scheduled" to "sent", and forgets earlier days.
    private func recordSentReminders(now: Date) {
        let calendar = Calendar.current
        let fired = scheduled.filter { $0.fireDate <= now }
        let sent = (sentToday + fired).filter { calendar.isDate($0.fireDate, inSameDayAs: now) }
        sentToday = Array(Dictionary(sent.map { ($0.fireDate, $0) }, uniquingKeysWith: { first, _ in first }).values)
            .sorted { $0.fireDate < $1.fireDate }
        save(sentToday, Key.sentToday)
        setScheduled(scheduled.filter { $0.fireDate > now })
    }

    private func setScheduled(_ reminders: [PlannedReminder]) {
        scheduled = reminders.sorted { $0.fireDate < $1.fireDate }
        save(scheduled, Key.scheduled)
        defaults.removeObject(forKey: Key.upcomingToday)
    }

    private func setExpected(_ reminders: [PlannedReminder]) {
        expected = reminders
        save(expected, Key.expected)
    }

    private func load(_ key: String) -> [PlannedReminder] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([PlannedReminder].self, from: $0) } ?? []
    }

    private func save(_ reminders: [PlannedReminder], _ key: String) {
        defaults.set(try? JSONEncoder().encode(reminders), forKey: key)
    }

    private func currentFSRS() -> FSRS {
        StudySettings.fsrs(desiredRetention: StudySettings.desiredRetention())
    }

    /// Clears reminders still in Notification Center whose card was deleted or reviewed since, and
    /// notices that no longer apply now that the app is running.
    private func removeStaleDeliveredReminders(context: ModelContext) async {
        let delivered = await center.deliveredNotifications()
        let currentWarning = AppExpiry.date.map { "\(Self.noticeIdentifierPrefix)expiry-\(Int($0.timeIntervalSince1970))" }
        let stale = delivered.compactMap { notification -> String? in
            let identifier = notification.request.identifier
            if identifier.hasPrefix(Self.noticeIdentifierPrefix) { return identifier == currentWarning ? nil : identifier }
            guard let target = ReminderPayload.target(from: notification.request.content.userInfo) else { return nil }
            let cardID = target.cardID
            let card = try? context.fetch(FetchDescriptor<Card>(predicate: #Predicate { $0.persistentModelID == cardID })).first
            return card?.reps == target.reps ? nil : notification.request.identifier
        }
        center.removeDeliveredNotifications(withIdentifiers: stale)
    }
}

import Foundation

/// A notification that isn't about particular cards. Pure logic, like `ReminderPlanner`.
nonisolated struct Notice: Equatable {
    var id: String
    var title: String
    var body: String
    var fireDate: Date

    /// Days of normal notifications, counting today. If StudyUp isn't opened and nothing is answered in
    /// that time, there's one a day saying cards are waiting. Every replan starts the count again.
    static let normalDays = 6

    /// The day before the install runs out, at the start of the active hours, so there's a day to reinstall.
    static func expiry(at expiry: Date, now: Date, settings: ReminderSettings, calendar: Calendar = .current) -> Notice? {
        let dayBefore = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: expiry))!
        let fireDate = ReminderSettings.time(settings.startMinute, on: dayBefore, calendar: calendar)
        guard fireDate > now else { return nil }
        let time = expiry.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: calendar.timeZone))
        return Notice(
            id: "expiry-\(Int(expiry.timeIntervalSince1970))", title: "StudyUp stops opening tomorrow",
            body: "Reinstall it from your Mac before \(time). Your cards are safe.", fireDate: fireDate
        )
    }

    /// The one notification of a quiet day, or of a day after the install ran out.
    static func waiting(at fireDate: Date, isExpired: Bool) -> Notice {
        Notice(
            id: "waiting-\(Int(fireDate.timeIntervalSince1970))", title: "Your cards are waiting",
            body: isExpired
                ? "StudyUp needs to be reinstalled from your Mac before it opens."
                : "Open StudyUp to get your usual notifications back.",
            fireDate: fireDate
        )
    }
}

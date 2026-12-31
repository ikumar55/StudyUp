import Foundation
import Testing
@testable import StudyUp

struct NoticeTests {
    /// Midnight, 2027-01-15, in Los Angeles.
    let dayStart = Date(timeIntervalSince1970: 1_800_000_000)
    let settings = ReminderSettings()  // from 9:00
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        return calendar
    }()

    @Test func readsTheExpiryDateInsideASignedProfile() throws {
        let plist = try PropertyListSerialization.data(fromPropertyList: ["ExpirationDate": dayStart], format: .xml, options: 0)
        let profile = Data([0x30, 0x82, 0x00, 0xFF]) + plist + Data([0x00, 0xA0, 0x82])
        #expect(AppExpiry.date(inProfile: profile) == dayStart)
        #expect(AppExpiry.date(inProfile: Data([0x30, 0x82])) == nil)
    }

    @Test func warnsTheMorningBeforeTheAppExpires() throws {
        let expiry = dayStart.addingTimeInterval((6 * 24 + 15) * 3600)
        let warning = try #require(Notice.expiry(at: expiry, now: dayStart, settings: settings, calendar: calendar))
        #expect(warning.fireDate == dayStart.addingTimeInterval((5 * 24 + 9) * 3600))
        #expect(warning.body.contains("3:00"))
    }

    @Test func noWarningOnceItsTimeHasPassed() {
        let expiry = dayStart.addingTimeInterval(39 * 3600)  // tomorrow at 3 PM
        #expect(Notice.expiry(at: expiry, now: dayStart.addingTimeInterval(10 * 3600), settings: settings, calendar: calendar) == nil)
    }

    @Test func waitingNoticeSaysWhenAReinstallIsNeeded() {
        #expect(!Notice.waiting(at: dayStart, isExpired: false).body.contains("reinstalled"))
        #expect(Notice.waiting(at: dayStart, isExpired: true).body.contains("reinstalled"))
    }
}

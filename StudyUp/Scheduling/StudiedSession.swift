import Foundation

/// Cards answered in one stretch in the app, for the Today timeline. Answers to a notification's cards
/// aren't here, since that notification's own stop shows them.
struct StudiedSession {
    let start: Date
    /// Each card once, in the order they were first answered.
    let cards: [Card]

    /// A longer break than this starts another stretch.
    static let longestBreak: TimeInterval = 30 * 60

    static func sessions(from logs: [ReviewLog], sent: [PlannedReminder]) -> [StudiedSession] {
        var sessions: [StudiedSession] = []
        var start: Date?
        var last = Date.distantPast
        var cards: [Card] = []
        func finish() {
            if let start { sessions.append(StudiedSession(start: start, cards: cards)) }
        }
        for log in logs.sorted(by: { $0.reviewedAt < $1.reviewedAt }) {
            guard let card = log.card else { continue }
            let wasSent = sent.contains { reminder in
                reminder.fireDate <= log.reviewedAt && card.syncID.map(reminder.cardIDs.contains) ?? false
            }
            if wasSent { continue }
            if start == nil || log.reviewedAt.timeIntervalSince(last) > longestBreak {
                finish()
                start = log.reviewedAt
                cards = []
            }
            last = log.reviewedAt
            if !cards.contains(where: { $0 === card }) { cards.append(card) }
        }
        finish()
        return sessions
    }
}

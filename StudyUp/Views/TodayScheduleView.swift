import SwiftData
import SwiftUI

/// Today as a timeline: the reminders already sent and what you studied in the app, where the day is now,
/// and the reminders still to come (with their cards). A sent one is checked off once its cards are answered; until then it says how
/// many wait, and they can be studied.
struct TodayScheduleView: View {
    @Environment(\.modelContext) private var context
    @Query private var allCards: [Card]
    @AppStorage(StudySettings.remindersEnabledKey) private var remindersEnabled = StudySettings.defaultRemindersEnabled
    private let scheduler = ReminderScheduler.shared

    var body: some View {
        // So "Now" moves past a notification that goes out while this is open.
        TimelineView(.everyMinute) { _ in
            let cardsByID = Dictionary(allCards.compactMap { card in card.syncID.map { ($0, card) } }, uniquingKeysWith: { first, _ in first })
            let past = past()
            let upcoming = scheduler.upcomingToday
            List {
                Section {
                    ForEach(past) { stop in
                        switch stop {
                        case .sent(let reminder):
                            row(reminder, cardsByID, isSent: true, isFirst: stop.id == past.first?.id)
                        case .studied(let session):
                            NavigationLink {
                                StudiedCardsView(session: session)
                            } label: {
                                StudiedRow(session: session, isFirst: stop.id == past.first?.id)
                            }
                            .timelineRow()
                        }
                    }
                    if !past.isEmpty {
                        NowRow(isLast: upcoming.isEmpty)
                    }
                    ForEach(upcoming) { reminder in
                        row(
                            reminder, cardsByID, isSent: false,
                            isFirst: past.isEmpty && reminder.id == upcoming.first?.id, isLast: reminder.id == upcoming.last?.id
                        )
                    }
                    if upcoming.isEmpty {
                        Text(remindersEnabled ? "No more notifications today." : "Notifications are off. Turn them on in Settings.")
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    if !upcoming.isEmpty {
                        Text(upcoming.contains { !($0.returning ?? []).isEmpty }
                            ? "New cards come back a few hours later, marked “Again”. Cards you get wrong come back in the next notification."
                            : "The plan updates as you study: cards you review early drop out, and cards you get wrong come back later today.")
                    }
                }
            }
            .environment(\.defaultMinListRowHeight, 0)
        }
        .navigationTitle("Today")
    }

    /// What's behind the day's "Now", in order.
    private enum PastStop: Identifiable {
        case sent(PlannedReminder)
        case studied(StudiedSession)

        var date: Date {
            switch self {
            case .sent(let reminder): reminder.fireDate
            case .studied(let session): session.start
            }
        }

        var id: String {
            switch self {
            case .sent: "sent-\(date.timeIntervalSince1970)"
            case .studied: "studied-\(date.timeIntervalSince1970)"
            }
        }
    }

    private func past() -> [PastStop] {
        let sent = scheduler.sentSoFarToday
        let dayStart = Calendar.current.startOfDay(for: .now)
        let logs = (try? context.fetch(FetchDescriptor<ReviewLog>(predicate: #Predicate { $0.reviewedAt >= dayStart }))) ?? []
        let studied = StudiedSession.sessions(from: logs, sent: sent)
        return (sent.map(PastStop.sent) + studied.map(PastStop.studied)).sorted { $0.date < $1.date }
    }

    private func row(
        _ reminder: PlannedReminder, _ cardsByID: [UUID: Card], isSent: Bool, isFirst: Bool, isLast: Bool = false
    ) -> some View {
        let cards = reminder.cardIDs.compactMap { cardsByID[$0] }
        return NavigationLink {
            ReminderCardsView(reminder: reminder, cards: cards, isSent: isSent)
        } label: {
            ReminderRow(reminder: reminder, cards: cards, isSent: isSent, isFirst: isFirst, isLast: isLast)
        }
        .timelineRow()
    }
}

private extension View {
    /// No gaps or separators, so the line runs through from row to row.
    func timelineRow() -> some View {
        listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
    }
}

/// One stop on the timeline: its time, its mark on the line, and what happens then.
private struct TimelineStop<Mark: View, Content: View>: View {
    let time: String
    var timeColor = Color.primary
    var isFirst = false
    var isLast = false
    @ViewBuilder let mark: Mark
    @ViewBuilder let content: Content

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var timeWidth = 68
    @ScaledMetric(relativeTo: .subheadline) private var markSize = 20
    private let topSpace: CGFloat = 12

    var body: some View {
        // At the largest text sizes the time goes over the text, which leaves both enough room.
        let isStacked = dynamicTypeSize.isAccessibilitySize
        HStack(alignment: .top, spacing: 12) {
            if !isStacked {
                timeText
                    .frame(width: timeWidth, alignment: .trailing)
                    .padding(.top, topSpace)
            }
            VStack(spacing: 0) {
                line.opacity(isFirst ? 0 : 1).frame(height: topSpace)
                mark.frame(width: markSize, height: markSize)
                line.opacity(isLast ? 0 : 1).frame(maxHeight: .infinity)
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                if isStacked { timeText }
                content
            }
            .padding(.top, topSpace)
            .padding(.bottom, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        // As tall as its text, with the line stretched to match.
        .fixedSize(horizontal: false, vertical: true)
    }

    private var timeText: some View {
        Text(time)
            .font(.subheadline.weight(.semibold).monospacedDigit())
            .foregroundStyle(timeColor)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
    }

    private var line: some View {
        Rectangle().fill(Color(.systemFill)).frame(width: 2)
    }
}

private struct ReminderRow: View {
    let reminder: PlannedReminder
    let cards: [Card]
    let isSent: Bool
    let isFirst: Bool
    let isLast: Bool

    var body: some View {
        let waiting = isSent ? unanswered(cards, sentAt: reminder.fireDate).count : 0
        let isDone = isSent && waiting == 0
        TimelineStop(
            time: reminder.fireDate.formatted(date: .omitted, time: .shortened),
            timeColor: isSent ? .secondary : .primary, isFirst: isFirst, isLast: isLast
        ) {
            if isDone {
                DoneMark()
            } else {
                Circle()
                    .strokeBorder(Color.accentColor, lineWidth: 2.5)
                    // Still waiting for an answer.
                    .overlay { if isSent { Circle().fill(Color.accentColor).padding(5.5) } }
            }
        } content: {
            Text(title(waiting: waiting, isDone: isDone))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isDone ? Color.secondary : .primary)
            CardTitles(cards: cards, returning: again, lineLimit: isDone ? 1 : 2)
        }
    }

    /// Cards coming up for the second time today, whether the first is still ahead or already done.
    private var again: Set<UUID> {
        guard !isSent else { return [] }
        let done = cards.filter { $0.lastReview.map(Calendar.current.isDateInToday) ?? false }
        return Set((reminder.returning ?? []) + done.compactMap(\.syncID))
    }

    private func title(waiting: Int, isDone: Bool) -> String {
        let count = waiting > 0 ? waiting : reminder.cardIDs.count
        let cards = "\(count) \(count == 1 ? "card" : "cards")"
        return isDone ? "\(cards) done" : isSent ? "\(cards) waiting" : cards
    }
}

/// Cards studied in the app, without a notification.
private struct StudiedRow: View {
    let session: StudiedSession
    let isFirst: Bool

    var body: some View {
        TimelineStop(
            time: session.start.formatted(date: .omitted, time: .shortened), timeColor: .secondary, isFirst: isFirst
        ) {
            DoneMark()
        } content: {
            Text("\(session.cards.count) \(session.cards.count == 1 ? "card" : "cards") done")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            CardTitles(cards: session.cards, lineLimit: 1)
        }
    }
}

private struct DoneMark: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.caption2.weight(.bold))
            .foregroundStyle(Color.rightAnswer)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.rightAnswer.opacity(0.16), in: Circle())
    }
}

private struct CardTitles: View {
    let cards: [Card]
    /// Cards that come up for the second time today by then.
    var returning: Set<UUID> = []
    let lineLimit: Int

    var body: some View {
        if !cards.isEmpty {
            Text(cards.map { card in
                let comesBack = card.syncID.map(returning.contains) ?? false
                return (comesBack ? "Again: " : "") + CardPreview.title(card)
            }.joined(separator: " · "))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .lineLimit(lineLimit)
        }
    }
}

/// Where the day is, between what went out and what's still to come.
private struct NowRow: View {
    let isLast: Bool

    var body: some View {
        TimelineStop(time: "Now", timeColor: .accentColor, isLast: isLast) {
            Circle().fill(Color.accentColor).padding(3)
        } content: {
            Capsule()
                .fill(Color.accentColor)
                .frame(height: 2)
                .padding(.top, 9)
                .accessibilityHidden(true)
        }
        .timelineRow()
    }
}

/// A sent reminder's cards that still wait to be answered (and come up, see `FolderModes`).
private func unanswered(_ cards: [Card], sentAt: Date) -> [Card] {
    cards.filter { FolderModes.shared.includes($0) && StudyQueue.isUnanswered($0, sentAt: sentAt) }
}

/// The cards a reminder covers, with a way to study them now: a planned one's instead of waiting,
/// a sent one's that weren't answered.
private struct ReminderCardsView: View {
    let reminder: PlannedReminder
    let cards: [Card]
    var isSent = false
    @Environment(\.modelContext) private var context
    @Environment(Presenter.self) private var presenter
    @AppStorage(StudySettings.newCardsPerDayKey) private var newCardsPerDay = StudySettings.defaultNewCardsPerDay
    @AppStorage(StudySettings.desiredRetentionKey) private var desiredRetention = StudySettings.defaultDesiredRetention

    var body: some View {
        let returning = Set(reminder.returning ?? [])
        let toStudy = (isSent ? unanswered(cards, sentAt: reminder.fireDate) : cards)
            .filter { StudyQueue.canStudyEarly($0) && !($0.syncID.map(returning.contains) ?? false) }
        let time = reminder.fireDate.formatted(date: .omitted, time: .shortened)
        List {
            // Above the cards, so a long list doesn't push it off the screen.
            if toStudy.isEmpty, !isSent, !cards.isEmpty {
                Section {
                    let one = cards.count == 1
                    Text(returning.isEmpty
                        ? "You just studied \(one ? "this" : "these"). Coming back at \(time) is what makes \(one ? "it" : "them") stick."
                        : "You'll see \(one ? "this" : "these") earlier today first. Coming back at \(time) is what makes \(one ? "it" : "them") stick.")
                        .foregroundStyle(.secondary)
                }
            } else if !toStudy.isEmpty {
                Section {
                    Button("Study These Now", systemImage: "play.fill") {
                        presenter.present(.make(
                            title: "Quick Review", cards: toStudy, context: context,
                            newCardsPerDay: newCardsPerDay, desiredRetention: desiredRetention
                        ))
                    }
                }
            }
            CardsSection(cards: cards, footer: "\(isSent ? "Sent at" : "Planned for") \(time).")
        }
        .navigationTitle(time)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The cards from one stretch of studying in the app.
private struct StudiedCardsView: View {
    let session: StudiedSession

    var body: some View {
        let time = session.start.formatted(date: .omitted, time: .shortened)
        List {
            CardsSection(cards: session.cards, footer: "Studied in the app at \(time).")
        }
        .navigationTitle(time)
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct CardsSection: View {
    let cards: [Card]
    let footer: String

    var body: some View {
        Section {
            ForEach(cards) { card in
                VStack(alignment: .leading, spacing: 4) {
                    CardRow(card: card)
                    if let path = card.folder?.path {
                        Text(path)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        } footer: {
            Text(footer)
        }
    }
}

enum CardPreview {
    /// A card's question as a short plain line, for lists.
    static func title(_ card: Card, limit: Int = 48) -> String {
        let plain = PlainText.from(markdown: ImageStore.replacingReferences(in: card.front))
            .replacingOccurrences(of: "\n", with: " ")
        return plain.count > limit ? "\(plain.prefix(limit - 1))…" : plain
    }
}

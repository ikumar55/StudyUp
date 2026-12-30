import SwiftData
import SwiftUI

/// Today's reminders as a timeline: the ones already sent, where the day is now, and the ones still to
/// come (with their cards). A sent one is checked off once its cards are answered; until then it says how
/// many wait, and they can be studied.
struct TodayScheduleView: View {
    @Query private var allCards: [Card]
    @AppStorage(StudySettings.remindersEnabledKey) private var remindersEnabled = StudySettings.defaultRemindersEnabled
    private let scheduler = ReminderScheduler.shared

    var body: some View {
        // So "Now" moves past a notification that goes out while this is open.
        TimelineView(.everyMinute) { _ in
            let cardsByID = Dictionary(allCards.compactMap { card in card.syncID.map { ($0, card) } }, uniquingKeysWith: { first, _ in first })
            let sent = scheduler.sentSoFarToday
            let upcoming = scheduler.upcomingToday
            List {
                Section {
                    ForEach(sent) { reminder in
                        row(reminder, cardsByID, isSent: true, isFirst: reminder.id == sent.first?.id)
                    }
                    if !sent.isEmpty {
                        NowRow(isLast: upcoming.isEmpty)
                    }
                    ForEach(upcoming) { reminder in
                        row(
                            reminder, cardsByID, isSent: false,
                            isFirst: sent.isEmpty && reminder.id == upcoming.first?.id, isLast: reminder.id == upcoming.last?.id
                        )
                    }
                    if upcoming.isEmpty {
                        Text(remindersEnabled ? "No more notifications today." : "Notifications are off. Turn them on in Settings.")
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    if !upcoming.isEmpty {
                        Text("The plan updates as you study: cards you review early drop out, and cards you get wrong come back later today.")
                    }
                }
            }
            .environment(\.defaultMinListRowHeight, 0)
        }
        .navigationTitle("Today")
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
                Image(systemName: "checkmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(Color.rightAnswer)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.rightAnswer.opacity(0.16), in: Circle())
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
            if !isDone, !cards.isEmpty {
                Text(cards.map { CardPreview.title($0) }.joined(separator: " · "))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private func title(waiting: Int, isDone: Bool) -> String {
        let count = waiting > 0 ? waiting : reminder.cardIDs.count
        let cards = "\(count) \(count == 1 ? "card" : "cards")"
        return isDone ? "\(cards) done" : isSent ? "\(cards) waiting" : cards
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
        let toStudy = isSent ? unanswered(cards, sentAt: reminder.fireDate) : cards
        List {
            // Above the cards, so a long list doesn't push it off the screen.
            if !(isSent && toStudy.isEmpty) {
                Section {
                    Button("Study These Now", systemImage: "play.fill") {
                        presenter.present(.make(
                            title: "Quick Review", cards: toStudy, context: context,
                            newCardsPerDay: newCardsPerDay, desiredRetention: desiredRetention
                        ))
                    }
                    .disabled(toStudy.isEmpty)
                }
            }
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
                Text("\(isSent ? "Sent at" : "Planned for") \(reminder.fireDate.formatted(date: .omitted, time: .shortened)).")
            }
        }
        .navigationTitle(reminder.fireDate.formatted(date: .omitted, time: .shortened))
        .navigationBarTitleDisplayMode(.inline)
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

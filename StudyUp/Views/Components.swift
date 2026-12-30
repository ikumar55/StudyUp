import SwiftData
import SwiftUI

extension Color {
    /// The answer buttons' text colors, also used faintly behind it (`AnswerButtonStyle`). Darker than
    /// the system ones in light mode and lighter in dark mode, so the small text is readable (4.5:1).
    static let wrongAnswer = Color(light: (0.70, 0.13, 0.13), dark: (1.00, 0.50, 0.47))
    static let rightAnswer = Color(light: (0.05, 0.40, 0.19), dark: (0.36, 0.82, 0.50))
    static let easyAnswer = Color(light: (0.08, 0.34, 0.74), dark: (0.45, 0.70, 1.00))

    init(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) {
        self.init(uiColor: UIColor { traits in
            let (red, green, blue) = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: red, green: green, blue: blue, alpha: 1)
        })
    }
}

/// Wrong, Right and Easy: a soft tint, so the card stands out rather than the buttons.
struct AnswerButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        let tint = colorScheme == .dark ? 0.24 : 0.14
        configuration.label
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 14)
            .background(color.opacity(configuration.isPressed ? tint * 2 : tint), in: RoundedRectangle(cornerRadius: 18))
            .contentShape(RoundedRectangle(cornerRadius: 18))
    }
}

/// "Study now": go through the cards now instead of waiting for notifications. No count, since the
/// "Today: N cards left" row (or a folder's badge) already gives one.
struct StudyButtonRow: View {
    /// Whether any card can be studied right now.
    let isReady: Bool
    /// Whether today's notifications will still bring cards (some may not be ready yet). Nil for a
    /// folder that's paused or out of focus, studied only on purpose.
    let hasCardsLeftToday: Bool?
    /// What studying covers, e.g. "Go through today's cards now".
    let readySummary: String
    /// Nothing is due, but there are new cards to start: the row offers those instead.
    var hasExtraNewCards = false
    let action: () -> Void

    @ScaledMetric(relativeTo: .headline) private var iconWidth = 38

    var body: some View {
        // Not a disabled button when nothing is ready: that would fade the text past reading.
        if isReady || learnsMore {
            Button(action: action) { content }
        } else {
            content.accessibilityElement(children: .combine)
        }
    }

    private var content: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.largeTitle)
                .foregroundStyle(isReady || learnsMore ? Color.accentColor : waiting ? .secondary : .green)
                .frame(width: iconWidth)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(isReady || learnsMore ? Color.accentColor : .primary)
                // A plain color: `.secondary` inside a button is a faint version of its blue.
                Text(summary)
                    .font(.subheadline)
                    .foregroundStyle(Color(.secondaryLabel))
            }
        }
        .padding(.vertical, 4)
    }

    /// Nothing is ready, but notifications will still bring cards later today.
    private var waiting: Bool { !isReady && hasCardsLeftToday == true }

    private var learnsMore: Bool { !isReady && hasExtraNewCards }

    private var icon: String {
        isReady ? "play.circle.fill" : learnsMore ? "plus.circle.fill" : waiting ? "clock.fill" : "checkmark.circle.fill"
    }

    private var title: String {
        isReady ? "Study now" : learnsMore ? "Learn new cards" : waiting ? "More later today" : "All caught up"
    }

    private var summary: String {
        if learnsMore { return "Start a few more today" }
        return switch (isReady, hasCardsLeftToday) {
        case (true, true), (true, nil): readySummary
        // After the day's last notification: what's ready now would come in tomorrow's first.
        case (true, false): "Get ahead on tomorrow's cards"
        case (false, true): "These cards aren't ready yet"
        case (false, _): "Nothing to study right now"
        }
    }
}

/// "Today: 8 cards left" with what's done and when the next notification is, or "8 cards later today"
/// when none can be studied yet. The ring fills as cards are answered. Opens today's schedule.
struct TodaySummaryRow: View {
    let cardsLeft: Int
    /// Whether any card can be studied right now (Home then has Study now under this row).
    let isReady: Bool
    /// Answers given today. A card that comes back counts again, so every answer moves the ring.
    let answered: Int
    let upcoming: [PlannedReminder]
    let remindersEnabled: Bool
    /// Notification permission was turned off for StudyUp in iOS Settings.
    var isBlockedInSettings = false
    let nextReminder: Date?
    @ScaledMetric(relativeTo: .headline) private var iconWidth = 38

    var body: some View {
        HStack(spacing: 14) {
            Group {
                if cardsLeft == 0 {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.largeTitle)
                        .foregroundStyle(.green)
                } else {
                    ProgressRing(progress: Double(answered) / Double(answered + cardsLeft))
                        .padding(4)
                }
            }
            .frame(width: iconWidth)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var title: String {
        if cardsLeft == 0 { return "All done for today" }
        let cards = "\(cardsLeft) \(cardsLeft == 1 ? "card" : "cards")"
        return isReady ? "Today: \(cards) left" : "\(cards) later today"
    }

    private var detail: String {
        guard remindersEnabled else { return isBlockedInSettings ? "Notifications are off in iOS Settings" : "Notifications are off" }
        if let next = upcoming.first {
            // Reads on from the line above: "Today: 3 cards left / Over 2 notifications · next at 5:15 PM".
            let time = next.fireDate.formatted(date: .omitted, time: .shortened)
            if answered > 0 { return "\(answered) done · next at \(time)" }
            return upcoming.count == 1 ? "Next notification at \(time)" : "Over \(upcoming.count) notifications · next at \(time)"
        }
        // What's left came in notifications you didn't answer.
        if cardsLeft > 0 { return "From earlier notifications" }
        if let nextReminder, !Calendar.current.isDateInToday(nextReminder) {
            return "\(answered > 0 ? "\(answered) done" : "No more notifications today") · next \(DueText.notificationTime(nextReminder))"
        }
        return answered > 0 ? "\(answered) done" : "No more notifications today"
    }
}

/// How much of today is done, as a ring that fills.
private struct ProgressRing: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color(.systemFill), lineWidth: 5)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .aspectRatio(1, contentMode: .fit)
        .animation(.easeOut(duration: 0.5), value: progress)
    }
}

/// A folder in a list, in its topic's color. A focused folder shows a target icon and a paused one a pause icon; folders
/// none of whose cards come up (paused, or out of focus) are dimmed.
struct FolderRow: View {
    let folder: Folder
    /// The folder's cards still to come today (`StudyQueue.leftToday`), shown as a badge.
    let dueCount: Int
    private let modes = FolderModes.shared

    var body: some View {
        let isActive = modes.isActive(folder)
        let color = folder.topicColor
        HStack {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(folder.name)
                        .foregroundStyle(isActive ? .primary : .secondary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                switch modes.mode(of: folder) {
                case .focused: Image(systemName: "scope").foregroundStyle(color.icon)
                case .paused: Image(systemName: "pause.circle.fill").foregroundStyle(.secondary)
                case .normal: Image(systemName: "folder.fill").foregroundStyle(isActive ? color.icon : .secondary)
                }
            }
            Spacer()
            if dueCount > 0 {
                Text("\(dueCount)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(color.icon.opacity(0.15), in: Capsule())
                    .foregroundStyle(color.text)
            }
        }
    }

    private var subtitle: String {
        let cardCount = folder.allCards.count
        let folderCount = folder.subfolders.count
        var parts = ["\(cardCount) \(cardCount == 1 ? "card" : "cards")"]
        if folderCount > 0 { parts.append("\(folderCount) \(folderCount == 1 ? "folder" : "folders")") }
        return parts.joined(separator: " · ")
    }
}

struct CardRow: View {
    let card: Card

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            MarkdownText(ImageStore.replacingReferences(in: card.front))
                .lineLimit(2)
                .foregroundStyle(.primary)
            Text(status)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var status: String {
        if card.state == .new { return "New" }
        let remaining = card.due.timeIntervalSinceNow
        return remaining <= 0 ? "Due now" : "Due \(DueText.comesBack(card.due))"
    }
}

/// Text-field alert for naming or renaming a folder.
struct FolderNameAlert: ViewModifier {
    let title: String
    @Binding var isPresented: Bool
    var initialName: String
    let onSave: (String) -> Void
    @State private var name = ""

    func body(content: Content) -> some View {
        content
            .alert(title, isPresented: $isPresented) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { onSave(trimmed) }
                }
            }
            .onChange(of: isPresented) { _, presented in
                if presented { name = initialName }
            }
    }
}

/// Confirms before deleting a folder, since it removes everything inside it.
struct DeleteFolderConfirmation: ViewModifier {
    @Environment(\.modelContext) private var context
    @Binding var folder: Folder?

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Delete \"\(folder?.name ?? "")\"?",
            isPresented: Binding(get: { folder != nil }, set: { if !$0 { folder = nil } }),
            titleVisibility: .visible,
            presenting: folder
        ) { folder in
            Button(deleteLabel(folder.allCards.count), role: .destructive) {
                context.deleteSyncing(folder)
            }
        } message: { _ in
            Text("All subfolders, cards and review history inside it will be deleted.")
        }
    }

    private func deleteLabel(_ cardCount: Int) -> String {
        switch cardCount {
        case 0: "Delete Folder"
        case 1: "Delete Folder and 1 Card"
        default: "Delete Folder and \(cardCount) Cards"
        }
    }
}

struct DeleteCardConfirmation: ViewModifier {
    @Environment(\.modelContext) private var context
    @Binding var card: Card?
    let onDelete: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "Delete this card?",
            isPresented: Binding(get: { card != nil }, set: { if !$0 { card = nil } }),
            titleVisibility: .visible,
            presenting: card
        ) { card in
            Button("Delete Card", role: .destructive) {
                context.deleteSyncing(card)
                onDelete()
            }
        } message: { _ in
            Text("Its review history will be deleted too.")
        }
    }
}

/// Pause / Focus for a folder, in its row's long-press menu and its own menu. Changing either
/// replans notifications, since it changes which cards come up.
struct FolderModeButtons: View {
    @Environment(\.modelContext) private var context
    let folder: Folder
    private let modes = FolderModes.shared

    var body: some View {
        switch modes.mode(of: folder) {
        case .normal:
            Button("Pause", systemImage: "pause.circle") { set(.paused) }
            Button("Focus", systemImage: "scope") { set(.focused) }
        case .paused:
            Button("Resume", systemImage: "play.circle") { set(.normal) }
        case .focused:
            Button("Stop Focusing", systemImage: "scope") { set(.normal) }
        }
    }

    private func set(_ mode: FolderModes.Mode) {
        modes.set(mode, for: folder)
        ReminderScheduler.shared.reschedule(context: context)
    }
}

extension View {
    func folderNameAlert(
        _ title: String, isPresented: Binding<Bool>, initialName: String = "", onSave: @escaping (String) -> Void
    ) -> some View {
        modifier(FolderNameAlert(title: title, isPresented: isPresented, initialName: initialName, onSave: onSave))
    }

    func deleteFolderConfirmation(_ folder: Binding<Folder?>) -> some View {
        modifier(DeleteFolderConfirmation(folder: folder))
    }

    func deleteCardConfirmation(_ card: Binding<Card?>, onDelete: @escaping () -> Void = {}) -> some View {
        modifier(DeleteCardConfirmation(card: card, onDelete: onDelete))
    }
}

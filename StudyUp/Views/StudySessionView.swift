import SwiftData
import SwiftUI

struct StudySessionView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let session: StudySession
    @State private var isRevealed = false
    /// The answer buttons appear where Show Answer was, so taps are ignored for a moment after each
    /// change: a double tap can't answer a card unread, or reveal the next one.
    @State private var ignoresTapsUntil = Date.distantPast
    @State private var isGoingBack = false

    var body: some View {
        NavigationStack {
            Group {
                if let card = session.current {
                    cardView(card)
                } else {
                    finishedView
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(session.title)
            .navigationSubtitle(session.current == nil ? "" : "\(session.queue.count) left")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
                if session.canUndo {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Undo Last Answer", systemImage: "arrow.uturn.backward", action: undo)
                    }
                }
            }
            .sensoryFeedback(trigger: isRevealed) { _, revealed in revealed ? .impact(weight: .light) : nil }
            .sensoryFeedback(trigger: session.reviewedCount) { old, new in
                guard new > old else { return nil }
                return session.current == nil ? .success : .impact(weight: .medium)
            }
        }
    }

    private func cardView(_ card: Card) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let folder = card.folder {
                        Text(folder.path)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(folder.topicColor.text)
                    }
                    CardContentView(text: card.front, style: .title2, weight: .semibold)
                    if isRevealed {
                        Divider()
                        CardContentView(text: card.back, style: .title3)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 26))
            .contentShape(Rectangle())
            .onTapGesture { reveal() }
            .padding(.horizontal)
            .padding(.top, 8)
            .id(card.persistentModelID)
            .transition(reduceMotion ? .opacity : .push(from: isGoingBack ? .leading : .trailing))

            controls
                .padding()
        }
    }

    @ViewBuilder
    private var controls: some View {
        if isRevealed {
            let now = Date.now
            let previews = session.previews(now: now)
            // Side by side, all the same height; stacked at the largest text sizes so nothing truncates.
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
            layout {
                gradeButton(.again, title: "Wrong", color: .wrongAnswer, preview: previews[.again], now: now)
                gradeButton(.good, title: "Right", color: .rightAnswer, preview: previews[.good], now: now)
                gradeButton(.easy, title: "Easy", color: .easyAnswer, preview: previews[.easy], now: now)
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            Button(action: reveal) {
                wideLabel("Show Answer")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
    }

    private func gradeButton(_ rating: Rating, title: String, color: Color, preview: CardSchedule?, now: Date) -> some View {
        Button {
            guard acceptsTap() else { return }
            isGoingBack = false
            withAnimation(.snappy(duration: 0.3)) {
                session.grade(rating, context: context)
                isRevealed = false
            }
            saveAndReplan()
        } label: {
            VStack(spacing: 2) {
                Text(title)
                    .font(.headline)
                if let preview {
                    Text(DueText.next(preview.due, from: now, rating: rating, lastReminder: ReminderSettings.load().lastReminder(on: now)))
                        .font(.caption)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(AnswerButtonStyle(color: color))
    }

    private var finishedView: some View {
        VStack(spacing: 0) {
            ContentUnavailableView {
                Label {
                    Text(session.reviewedCount == 0 ? "Nothing to study right now" : "Done for now")
                } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            } description: {
                if session.reviewedCount > 0 {
                    Text("You reviewed \(session.reviewedCount) \(session.reviewedCount == 1 ? "card" : "cards").")
                }
                if let next = nextNotification { Text(next) }
            }
            .frame(maxHeight: .infinity)

            // Where the answer buttons were, so your thumb is already there.
            VStack(spacing: 10) {
                if session.moreDueCount > 0 {
                    Button {
                        guard acceptsTap() else { return }
                        withAnimation(.snappy(duration: 0.3)) { session.keepGoing() }
                    } label: {
                        wideLabel("Keep Going (\(session.moreDueCount) more)")
                    }
                    .buttonStyle(.borderedProminent)
                    Button { finish() } label: { wideLabel("Done") }
                        .buttonStyle(.bordered)
                } else {
                    Button { finish() } label: { wideLabel("Done") }
                        .buttonStyle(.borderedProminent)
                }
            }
            .controlSize(.large)
            .padding()
        }
    }

    private func wideLabel(_ title: String) -> some View {
        Text(title)
            .font(.headline)
            .frame(maxWidth: .infinity)
    }

    /// "Next notification at 2:15 PM", so it's clear when cards come back.
    private var nextNotification: String? {
        let scheduler = ReminderScheduler.shared
        guard ReminderSettings.load().isEnabled, scheduler.canSchedule, let next = scheduler.nextReminderDate else { return nil }
        return "Next notification \(DueText.notificationTime(next))"
    }

    private func reveal() {
        guard !isRevealed, acceptsTap() else { return }
        withAnimation(.easeOut(duration: 0.2)) { isRevealed = true }
    }

    /// Takes back the last answer and shows that card with its answer, ready to grade again.
    private func undo() {
        isGoingBack = true
        ignoresTapsUntil = .now.addingTimeInterval(0.4)
        withAnimation(.snappy(duration: 0.3)) {
            session.undo(context: context)
            isRevealed = true
        }
        saveAndReplan()
    }

    private func finish() {
        guard acceptsTap() else { return }
        dismiss()
    }

    private func acceptsTap() -> Bool {
        guard Date.now >= ignoresTapsUntil else { return false }
        ignoresTapsUntil = .now.addingTimeInterval(0.4)
        return true
    }

    private func saveAndReplan() {
        try? context.save()
        // So a reminder planned for this card doesn't go off while you're still studying. Right away after
        // the last card, since the "Done for now" screen says when the next one is.
        if session.current == nil {
            ReminderScheduler.shared.reschedule(context: context)
        } else {
            ReminderScheduler.shared.rescheduleSoon(context: context)
        }
    }
}

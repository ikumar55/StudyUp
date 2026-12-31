import SwiftUI
import UIKit
import UserNotifications
import UserNotificationsUI

/// Shown when a reminder is long-pressed: the question above a Show Answer button, then the answer above
/// Wrong/Right/Easy, so there's a moment to remember first, as in a study session.
/// Reads the payload the app writes in ReminderPayload (StudyUp/Reminders/NotificationHandling.swift),
/// so the keys and action identifiers here must match it.
final class NotificationViewController: UIViewController, UNNotificationContentExtension {
    private enum Key {
        static let front = "front"
        static let back = "back"
        static let path = "path"
        static let intervals = "intervals"
    }

    /// Matches GradeAction in the app: Wrong, Right, Easy.
    private static let actions = [("grade.1", "Wrong"), ("grade.3", "Right"), ("grade.4", "Easy")]

    /// Handled here, never sent to the app.
    private static let showAnswer = "show-answer"

    private let host = UIHostingController(rootView: AnswerView(path: "", front: "", back: ""))
    private var intervals: [String] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        host.view.backgroundColor = .clear
        host.view.translatesAutoresizingMaskIntoConstraints = false
        addChild(host)
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)
    }

    func didReceive(_ notification: UNNotification) {
        let content = notification.request.content
        let info = content.userInfo
        host.rootView = AnswerView(
            path: info[Key.path] as? String ?? content.title,
            front: info[Key.front] as? String ?? content.body,
            back: info[Key.back] as? String ?? "",
            frontImages: Self.images(in: content.attachments, prefix: "question-"),
            backImages: Self.images(in: content.attachments, prefix: "answer-")
        )

        intervals = info[Key.intervals] as? [String] ?? []
        fitToContent()
        extensionContext?.notificationActions = [UNNotificationAction(identifier: Self.showAnswer, title: "Show Answer")]
    }

    func didReceive(
        _ response: UNNotificationResponse,
        completionHandler completion: @escaping (UNNotificationContentExtensionResponseOption) -> Void
    ) {
        guard response.actionIdentifier == Self.showAnswer else { return completion(.dismissAndForwardAction) }
        host.rootView.isRevealed = true
        fitToContent()
        extensionContext?.notificationActions = gradeActions
        completion(.doNotDismiss)
    }

    /// Each button says where it sends the card next, e.g. "Right · in 4 days".
    private var gradeActions: [UNNotificationAction] {
        Self.actions.enumerated().map { index, action in
            let (identifier, title) = action
            let interval = intervals.count == Self.actions.count ? intervals[index] : ""
            return UNNotificationAction(
                identifier: identifier,
                title: interval.isEmpty ? title : "\(title) · \(interval)",
                options: identifier == "grade.1" ? [.destructive] : []
            )
        }
    }

    private func fitToContent() {
        let width = max(view.bounds.width, 1)
        let fitted = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        preferredContentSize = CGSize(width: width, height: fitted.height)
    }
}

extension NotificationViewController {
    /// Images the app attached to the reminder, identified by "question-" or "answer-" prefixes.
    static func images(in attachments: [UNNotificationAttachment], prefix: String) -> [UIImage] {
        attachments.filter { $0.identifier.hasPrefix(prefix) }.compactMap { attachment in
            // Attachments live in the notification system's store, outside the extension's sandbox.
            let url = attachment.url
            guard url.startAccessingSecurityScopedResource() else { return UIImage(contentsOfFile: url.path) }
            defer { url.stopAccessingSecurityScopedResource() }
            return UIImage(contentsOfFile: url.path)
        }
    }
}

private struct AnswerView: View {
    let path: String
    let front: String
    let back: String
    var frontImages: [UIImage] = []
    var backImages: [UIImage] = []
    var isRevealed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !path.isEmpty {
                Text(path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            side(front, style: .headline, weight: .semibold)
            images(frontImages)
            if isRevealed {
                Divider()
                side(back, style: .body)
                images(backImages)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    @ViewBuilder
    private func images(_ images: [UIImage]) -> some View {
        ForEach(Array(images.enumerated()), id: \.offset) { _, image in
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 260, alignment: .leading)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }

    /// One side of the card, rendered like the app does (Shared/). Images come from the
    /// notification's attachments instead, since the extension can't read the app's files.
    @ViewBuilder
    private func side(_ text: String, style: UIFont.TextStyle, weight: UIFont.Weight = .regular) -> some View {
        ForEach(Array(CardContent.blocks(from: text).enumerated()), id: \.offset) { _, block in
            switch block {
            case .text(let markdown):
                RichText(text: markdown, style: style, weight: weight)
            case .math(let latex):
                MathBlock(latex: latex, style: style)
            case .code(let language, let code):
                Text(CodeHighlighter.highlight(code, language: language))
                    .font(.system(.footnote, design: .monospaced))
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
            case .image:
                EmptyView()
            }
        }
    }
}

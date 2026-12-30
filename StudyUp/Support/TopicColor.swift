import SwiftData
import SwiftUI

/// Each topic gets a color by itself, so you know the subject at a glance: on its folders and badges,
/// and over the question while studying. Worked out from the topics' ids, so there's nothing to set up,
/// store or sync. Blue is left out (it means "tap this"), as are the answer buttons' red and green.
struct TopicColor {
    /// For folder icons and the badge's tint.
    let icon: Color
    /// For small text: darker in light mode and lighter in dark mode, so it's readable (4.5:1).
    let text: Color

    static let palette: [TopicColor] = [
        // Violet, orange, teal, pink, indigo.
        TopicColor(light: (0.55, 0.36, 0.94), lightText: (0.45, 0.25, 0.80), dark: (0.75, 0.62, 1.00)),
        TopicColor(light: (0.93, 0.45, 0.08), lightText: (0.66, 0.27, 0.00), dark: (1.00, 0.64, 0.32)),
        TopicColor(light: (0.06, 0.60, 0.65), lightText: (0.00, 0.42, 0.46), dark: (0.35, 0.80, 0.84)),
        TopicColor(light: (0.90, 0.29, 0.57), lightText: (0.70, 0.10, 0.41), dark: (1.00, 0.55, 0.76)),
        TopicColor(light: (0.36, 0.43, 0.90), lightText: (0.24, 0.32, 0.72), dark: (0.60, 0.68, 1.00)),
    ]

    private init(light: (CGFloat, CGFloat, CGFloat), lightText: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) {
        icon = Color(light: light, dark: dark)
        text = Color(light: lightText, dark: dark)
    }

    /// Which palette color each topic gets. An id picks its own color; if an older topic has it already,
    /// it takes the next free one, so no two match until the palette runs out. Adding a topic never
    /// changes the others.
    /// - Parameter ids: The topics' ids, oldest topic first.
    static func assign(_ ids: [UUID], colorCount: Int = palette.count) -> [UUID: Int] {
        var colors: [UUID: Int] = [:]
        var used = Set<Int>()
        for id in ids {
            if used.count == colorCount { used = [] }
            // Not `hashValue`, which changes every launch.
            var color = withUnsafeBytes(of: id.uuid) { $0.reduce(0) { $0 + Int($1) } } % colorCount
            while used.contains(color) { color = (color + 1) % colorCount }
            used.insert(color)
            colors[id] = color
        }
        return colors
    }
}

extension Folder {
    /// The color of the topic this folder is in.
    var topicColor: TopicColor {
        let topic = sequence(first: self, next: \.parent).reduce(self) { $1 }
        let topics = (try? modelContext?.fetch(FetchDescriptor<Folder>(
            predicate: #Predicate { $0.parent == nil }, sortBy: [SortDescriptor(\.createdAt), SortDescriptor(\.name)]
        ))) ?? []
        let colors = TopicColor.assign(topics.compactMap(\.syncID))
        return topic.syncID.flatMap { colors[$0] }.map { TopicColor.palette[$0] } ?? TopicColor.palette[0]
    }
}

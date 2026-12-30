import Foundation
import Testing
@testable import StudyUp

@MainActor
struct TopicColorTests {
    private func ids(_ count: Int) -> [UUID] {
        (0..<count).map { UUID(uuidString: String(format: "00000000-0000-4000-8000-%012X", $0 * 7))! }
    }

    @Test func topicsGetDifferentColorsUntilTheyRunOut() {
        let count = TopicColor.palette.count
        let ids = ids(count * 2)
        let colors = TopicColor.assign(ids)
        #expect(Set(ids.prefix(count).compactMap { colors[$0] }).count == count)
        #expect(Set(ids.suffix(count).compactMap { colors[$0] }).count == count)
    }

    @Test func addingATopicKeepsTheOthersColors() {
        let ids = ids(12)
        let all = TopicColor.assign(ids)
        for count in 1..<12 {
            let some = TopicColor.assign(Array(ids.prefix(count)))
            #expect(some.allSatisfy { all[$0.key] == $0.value })
        }
    }

    @Test func theSameIdsAlwaysGetTheSameColors() {
        // Fixed values: a color that changed between launches would defeat the point.
        let id = UUID(uuidString: "00000000-0000-4000-8000-000000000000")!
        #expect(TopicColor.assign([id], colorCount: 5)[id] == (0x40 + 0x80) % 5)
    }
}

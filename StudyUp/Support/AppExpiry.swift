import Foundation

/// When this install stops opening. Apps built with a free Apple developer account run for 7 days; the
/// date is in the signing profile Xcode puts inside the app. Nil on the simulator, which has no profile.
nonisolated enum AppExpiry {
    static let date: Date? = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
        .flatMap { try? Data(contentsOf: $0) }
        .flatMap(date(inProfile:))

    /// The profile is a signed file with a plist inside it as plain text.
    static func date(inProfile data: Data) -> Date? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil)
        else { return nil }
        return (plist as? [String: Any])?["ExpirationDate"] as? Date
    }
}

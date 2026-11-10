import Foundation
import SwiftData
import Testing
import UIKit
@testable import StudyUp

/// Syncs against a real StudyUp server. Runs only when the server's address is given, e.g.
///   (cd web && STUDYUP_DB=/tmp/test.db PORT=8799 node server/index.ts) &
///   TEST_RUNNER_STUDYUP_SERVER=http://localhost:8799 xcodebuild test … -only-testing:StudyUpTests/SyncIntegrationTests
/// The simulator shares the Mac's network, so localhost reaches the server and counts as "this Mac".
@MainActor
// Serialized: the tests share a UserDefaults suite and Keychain item.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["STUDYUP_SERVER"] != nil))
struct SyncIntegrationTests {
    let server = URL(string: ProcessInfo.processInfo.environment["STUDYUP_SERVER"] ?? "http://localhost:8799")!
    let container: ModelContainer
    let context: ModelContext
    let engine: SyncEngine
    let images = ImageStore(directory: FileManager.default.temporaryDirectory.appending(path: "SyncIntegrationImages-\(UUID())"))

    init() throws {
        container = try Persistence.makeContainer(inMemory: true)
        context = container.mainContext
        let defaults = UserDefaults(suiteName: "SyncIntegrationTests")!
        defaults.removePersistentDomain(forName: "SyncIntegrationTests")
        engine = SyncEngine(defaults: defaults, keychain: KeychainItem(account: "integration-test"), images: images)
    }

    private func api(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> Any? {
        var request = URLRequest(url: server.appending(path: path))
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, _) = try await URLSession.shared.data(for: request)
        return data.isEmpty ? nil : try JSONSerialization.jsonObject(with: data)
    }

    private func pairAndSync() async throws {
        let pairing = try #require(try await api("POST", "api/pairing-code") as? [String: Any])
        try await engine.pair(baseURL: server, code: try #require(pairing["code"] as? String), context: context)
        #expect(engine.status == .idle, "\(engine.status)")
    }

    @Test func cardsFlowBothWays() async throws {
        defer { engine.unpair() }

        // Written on the phone before pairing.
        let phoneFolder = Folder(name: "Phone Topic \(UUID().uuidString.prefix(6))")
        context.insert(phoneFolder)
        let phoneCard = Card(front: "Written on the phone", back: "A")
        context.insert(phoneCard)
        phoneCard.folder = phoneFolder
        phoneCard.record(.good, fsrs: FSRS(), context: context, now: .now)

        try await pairAndSync()
        #expect(engine.isPaired)

        // The Mac now has the phone's folder, card, and progress.
        let library = try #require(try await api("GET", "api/library") as? [String: Any])
        let macCards = try #require(library["cards"] as? [[String: Any]])
        let uploaded = try #require(macCards.first { ($0["id"] as? String) == phoneCard.syncID!.uuidString.lowercased() })
        #expect(uploaded["front"] as? String == "Written on the phone")
        #expect((uploaded["progress"] as? [String: Any])?["reps"] as? Int == 1)

        // Written on the Mac, then synced to the phone.
        let macFolderID = phoneFolder.syncID!.uuidString.lowercased()
        _ = try await api("POST", "api/cards", ["folderId": macFolderID, "front": "Written on the Mac", "back": "B"])
        await engine.sync(context: context)
        #expect(engine.status == .idle, "\(engine.status)")
        #expect(phoneFolder.cards.map(\.front).sorted() == ["Written on the Mac", "Written on the phone"])

        // Deleted on the phone, then gone on the Mac.
        context.deleteSyncing(phoneFolder)
        await engine.sync(context: context)
        let after = try #require(try await api("GET", "api/library") as? [String: Any])
        let remaining = (after["folders"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        #expect(!remaining.contains(macFolderID))
    }

    /// A card written on the phone in a folder the Mac has just deleted must not vanish: the Mac moves it
    /// to Unfiled and the phone follows, instead of deleting it along with the folder.
    @Test func aCardWrittenInAFolderDeletedOnTheMacIsKept() async throws {
        defer { engine.unpair() }
        let folder = Folder(name: "Doomed \(UUID().uuidString.prefix(6))")
        context.insert(folder)
        let existing = Card(front: "Already there", back: "A")
        context.insert(existing)
        existing.folder = folder
        try await pairAndSync()

        _ = try await api("DELETE", "api/folders/\(folder.syncID!.uuidString.lowercased())")
        try await Task.sleep(for: .milliseconds(50))
        let written = Card(front: "Written after the Mac deleted the folder", back: "B")
        context.insert(written)
        written.folder = folder
        await engine.sync(context: context)
        #expect(engine.status == .idle, "\(engine.status)")

        let cards = try context.fetch(FetchDescriptor<Card>())
        let kept = try #require(cards.first { $0.front == written.front })
        #expect(kept.folder?.name == "Unfiled")
        #expect(kept.folder?.parent == nil)
        #expect(!cards.contains { $0.front == "Already there" }, "the card that was there before the delete goes with the folder")

        let library = try #require(try await api("GET", "api/library") as? [String: Any])
        let macCard = try #require((library["cards"] as? [[String: Any]])?.first { ($0["front"] as? String) == written.front })
        let macFolder = try #require((library["folders"] as? [[String: Any]])?.first { ($0["id"] as? String) == (macCard["folderId"] as? String) })
        #expect(macFolder["name"] as? String == "Unfiled")
    }

    @Test func imagesFlowBothWays() async throws {
        defer { engine.unpair() }
        let folder = Folder(name: "Images \(UUID().uuidString.prefix(6))")
        context.insert(folder)

        // An image added on the phone reaches the Mac.
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200), format: format).pngData { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        }
        let phoneImage = try images.add(photo)
        let card = Card(front: "Phone question", back: ImageStore.snippet(for: phoneImage))
        context.insert(card)
        card.folder = folder
        try await pairAndSync()

        let uploaded = try await URLSession.shared.data(from: server.appending(path: "api/images/\(phoneImage.uuidString.lowercased())"))
        #expect((uploaded.1 as? HTTPURLResponse)?.statusCode == 200)
        #expect(UIImage(data: uploaded.0)?.size == CGSize(width: 300, height: 200))

        // An image pasted in the web app reaches the phone.
        var upload = URLRequest(url: server.appending(path: "api/images"))
        upload.httpMethod = "POST"
        upload.httpBody = photo
        let (body, _) = try await URLSession.shared.data(for: upload)
        let macImage = try #require((try JSONSerialization.jsonObject(with: body) as? [String: Any])?["id"] as? String)
        _ = try await api("POST", "api/cards", [
            "folderId": folder.syncID!.uuidString.lowercased(), "front": "Mac question", "back": "![](image:\(macImage))",
        ])
        await engine.sync(context: context)
        #expect(engine.status == .idle, "\(engine.status)")
        #expect(images.data(for: try #require(UUID(uuidString: macImage)))?.data == photo)
    }

    /// A restored or replaced Mac database is behind what the phone has seen. The Mac notices (the
    /// phone's cursor is past its own) and changes its database id; the phone then syncs everything.
    @Test func aReplacedMacDatabaseGetsAFullSync() async throws {
        defer { engine.unpair() }
        let folder = Folder(name: "Replaced \(UUID().uuidString.prefix(6))")
        context.insert(folder)
        let studied = Card(front: "Studied on the phone", back: "A")
        context.insert(studied)
        studied.folder = folder
        studied.record(.good, fsrs: FSRS(), context: context, now: .now)
        try await pairAndSync()
        let defaults = UserDefaults(suiteName: "SyncIntegrationTests")!
        let firstDatabase = try #require(defaults.string(forKey: "sync.databaseID"))
        #expect(!studied.reviewLogs.isEmpty && studied.reviewLogs.allSatisfy(\.isSynced))

        // Written on the Mac, but the phone's cursor says it has seen far more than the Mac has.
        _ = try await api("POST", "api/cards", ["folderId": folder.syncID!.uuidString.lowercased(), "front": "Written on the Mac", "back": "B"])
        defaults.set(10_000_000, forKey: "sync.cursor")
        await engine.sync(context: context)

        #expect(engine.status == .idle, "\(engine.status)")
        #expect(defaults.string(forKey: "sync.databaseID") != firstDatabase)
        #expect(folder.cards.map(\.front).sorted() == ["Studied on the phone", "Written on the Mac"])
        #expect(defaults.integer(forKey: "sync.cursor") < 10_000_000)
        #expect(!studied.reviewLogs.isEmpty && studied.reviewLogs.allSatisfy(\.isSynced))
    }

    @Test func wrongCodeIsRejected() async throws {
        await #expect(throws: (any Error).self) {
            try await engine.pair(baseURL: server, code: "000000", context: context)
        }
        #expect(!engine.isPaired)
    }
}

import AppKit
import Foundation
import Testing
import TypefluxMediaProtocol
@testable import Typeflux

private let storedPNG = Data([0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10, 0, 0, 0, 13])

@Suite("Clipboard items stay pasteable", .exclusiveUIState)
@MainActor struct ClipboardPasteAvailabilityTests {
    private func item(_ payload: ClipboardItem.Payload, files: [String] = [], image: String? = nil) -> ClipboardItem {
        ClipboardItem(id: UUID(), payload: payload, date: Date(), text: payload == .text ? "hello" : nil,
                      filePaths: files, imagePath: image, imagePixelWidth: nil, imagePixelHeight: nil,
                      byteSize: 1, contentHash: UUID().uuidString, sourceBundleID: nil, sourceAppName: nil,
                      isPinned: false, snippet: nil)
    }

    private func storeDirectory() throws -> (root: URL, images: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("clip-paste-\(UUID().uuidString)")
        let images = root.appendingPathComponent("clipboard-images", isDirectory: true)
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        return (root, images)
    }

    private func entry(image url: URL) -> ClipboardEntry {
        ClipboardFeed.entry(for: item(.image, image: url.path))
    }

    /// A worker that never admits work, as when the media helper is quarantined.
    private var quarantinedWorker: MediaWorker {
        MediaWorker(executable: URL(fileURLWithPath: "/usr/bin/true"), requiresLifecycle: true, run: { _, _ in
            Issue.record("A quarantined helper must not run"); throw MediaFailure.unavailable
        })
    }

    /// A worker that admits work but whose helper fails.
    private var failingWorker: MediaWorker {
        MediaWorker(executable: URL(fileURLWithPath: "/usr/bin/true"), run: { _, _ in throw MediaFailure.unavailable })
    }

    @Test func `moved files and missing stored images are hidden while text stays`() {
        let present: Set<String> = ["/a", "/b", "/img.png"]
        let items = [item(.text), item(.files, files: ["/a", "/b"]), item(.files, files: ["/a", "/gone"]),
                     item(.image, image: "/img.png"), item(.image, image: "/gone.png"), item(.image)]
        let kept = ClipboardFeed.pastable(items) { present.contains($0) }
        #expect(kept.map(\.id) == [items[0].id, items[1].id, items[3].id])
    }

    @Test func `panel entries skip items that cannot be pasted`() {
        let files = item(.files, files: ["/gone"]), text = item(.text)
        let entries = ClipboardFeed.entries(clipboardItems: [files, text], voiceRecords: [],
                                            pinnedVoiceRecordIDs: []) { _ in false }
        #expect(entries.map(\.id) == [ClipboardFeed.entry(for: text).id])
    }

    @Test func `only files directly inside the image store count as stored`() throws {
        let (root, images) = try storeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(AskWorkflowImage.isStoredClipboardImage(images.appendingPathComponent("a.png"), in: images))
        #expect(!AskWorkflowImage.isStoredClipboardImage(root.appendingPathComponent("a.png"), in: images))
        #expect(!AskWorkflowImage.isStoredClipboardImage(
            images.appendingPathComponent("nested/a.png"), in: images))
    }

    @Test func `stored PNG is copied as is without a TIFF`() async throws {
        let (root, images) = try storeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = images.appendingPathComponent("a.png")
        try storedPNG.write(to: url)
        let image = try await AskWorkflowImage.storedClipboardPNG(url)
        #expect(image.png == storedPNG)
        #expect(image.tiff.isEmpty)
        #expect(image.sourceRevision?.matches(url) == true)
    }

    @Test func `stored file that is not a PNG is refused`() async throws {
        let (root, images) = try storeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = images.appendingPathComponent("a.png")
        try Data("not an image".utf8).write(to: url)
        await #expect(throws: MediaFailure.unreadable) { try await AskWorkflowImage.storedClipboardPNG(url) }
    }

    @Test func `stored image still pastes while the helper is quarantined`() async throws {
        let (root, images) = try storeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = images.appendingPathComponent("a.png")
        try storedPNG.write(to: url)
        let preparation = ClipboardImagePreparation.make(for: entry(image: url), worker: quarantinedWorker,
                                                         storedImages: images)
        #expect(preparation.isCurrent())
        let image = try await preparation.prepare()
        #expect(image?.png == storedPNG)
    }

    @Test func `stored image falls back when the helper fails`() async throws {
        let (root, images) = try storeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = images.appendingPathComponent("a.png")
        try storedPNG.write(to: url)
        let preparation = ClipboardImagePreparation.make(for: entry(image: url), worker: failingWorker,
                                                         storedImages: images)
        let image = try await preparation.prepare()
        #expect(image?.png == storedPNG)
    }

    @Test func `images outside the store keep requiring the helper`() async throws {
        let (root, images) = try storeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("outside.png")
        try storedPNG.write(to: url)
        let preparation = ClipboardImagePreparation.make(for: entry(image: url), worker: quarantinedWorker,
                                                         storedImages: images)
        #expect(!preparation.isCurrent())
        await #expect(throws: (any Error).self) { _ = try await preparation.prepare() }
    }

    @Test func `fallback image is written to the pasteboard as PNG only`() throws {
        let (root, images) = try storeDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = images.appendingPathComponent("a.png")
        try storedPNG.write(to: url)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("typeflux-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let image = AskWorkflowImage.Clipboard(png: storedPNG, tiff: Data(),
                                               reservation: .init(release: {}),
                                               sourceRevision: try ClipboardImageRevision(url))
        let actions = SystemClipboardContentActions(pasteboard: pasteboard)
        #expect(actions.writeToPasteboard(entry(image: url), asPlainText: false, image: image))
        #expect(pasteboard.data(forType: .png) == storedPNG)
        // Only the PNG is declared; the system may still convert it on request.
        #expect(pasteboard.pasteboardItems?.first?.types == [.png])
    }
}

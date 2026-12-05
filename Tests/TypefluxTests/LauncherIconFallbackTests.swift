import AppKit
import Testing
import TypefluxMediaProtocol
@testable import Typeflux

@Suite("Launcher application icons fall back when the helper fails", .exclusiveUIState)
@MainActor struct LauncherIconFallbackTests {
    private let app = MediaNativeIcon(kind: .application, value: "private.fixture.application")
    private let bundle = MediaNativeIcon(kind: .file, value: "/Applications/Fixture.app")

    private func pixels() -> NSImage {
        NSImage(cgImage: AskAttachmentFixture.image(width: 4, height: 4), size: .init(width: 4, height: 4))
    }

    @Test func failedHelperDecodeUsesTheInProcessIcon() async throws {
        var lookups = 0
        let cache = AskLauncherIconCache(immediateLookup: { _, _ in lookups += 1; return pixels() },
                                         decode: { _ in throw MediaFailure.unavailable })
        for icon in [app, bundle] {
            let result = try await cache.load(icon)
            #expect(result.images.count == 1 && result.images.first?.width == AskLauncherIconCache.pixelEdge(for: icon))
            #expect(cache.cached(icon)?.images.first === result.images.first)
        }
        #expect(lookups == 2)
        // The rescued icon is cached, so a later load never asks the helper again.
        _ = try await cache.load(app)
        #expect(lookups == 2)
        cache.clear()
    }

    @Test func cancellationNeverFallsBack() async {
        var lookups = 0
        let cache = AskLauncherIconCache(immediateLookup: { _, _ in lookups += 1; return pixels() },
                                         decode: { _ in throw CancellationError() })
        await #expect(throws: CancellationError.self) { try await cache.load(app) }
        #expect(lookups == 0 && cache.cached(app) == nil)
        cache.clear()
    }

    @Test func privateFileIconsKeepTheHelperFailure() async {
        var lookups = 0
        let cache = AskLauncherIconCache(immediateLookup: { _, _ in lookups += 1; return pixels() },
                                         decode: { _ in throw MediaFailure.unreadable })
        let file = MediaNativeIcon(kind: .file, value: "/private/fixture.txt")
        await #expect(throws: MediaFailure.self) {
            try await cache.load(file, revision: Date(timeIntervalSince1970: 1_000))
        }
        #expect(lookups == 0)
        cache.clear()
    }

    @Test func missingSystemIconRethrowsTheHelperFailure() async {
        let cache = AskLauncherIconCache(immediateLookup: { _, _ in nil },
                                         decode: { _ in throw MediaFailure.unavailable })
        await #expect(throws: MediaFailure.self) { try await cache.load(app) }
        #expect(cache.cached(app) == nil)
        cache.clear()
    }
}

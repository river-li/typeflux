import Foundation
@testable import Typeflux
import XCTest

final class LocalModelExistingFolderTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        roots.forEach { try? FileManager.default.removeItem(at: $0) }
        roots = []
        super.tearDown()
    }

    private func temporaryDirectory(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("typeflux-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        roots.append(url)
        return url
    }

    /// Temporary folders appear as both /var/... and /private/var/...; compare real paths.
    private func canonical(_ path: String?) -> String? {
        guard let path, let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private func makeManager() throws -> LocalModelManager {
        LocalModelManager(
            applicationSupportURL: try temporaryDirectory("support"),
            bundledModelsRootURL: try temporaryDirectory("bundled")
        )
    }

    /// The layout WhisperKit apps leave in a Hugging Face cache.
    @discardableResult
    private func writeWhisperKitModel(_ variant: String, below root: URL) throws -> URL {
        let folder = root.appendingPathComponent("models/argmaxinc/whisperkit-coreml/openai_whisper-\(variant)",
                                                 isDirectory: true)
        for component in ["MelSpectrogram", "AudioEncoder", "TextDecoder"] {
            let weights = folder.appendingPathComponent("\(component).mlmodelc/weights", isDirectory: true)
            try FileManager.default.createDirectory(at: weights, withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: weights.appendingPathComponent("weight.bin"))
        }
        return folder
    }

    func testLinkingTheModelFolderRecordsItInPlace() throws {
        let manager = try makeManager()
        let cache = try temporaryDirectory("hub")
        let folder = try writeWhisperKitModel("large-v3", below: cache)

        let linked = try manager.linkExistingModel(.whisperLocalLarge, folder: folder)

        XCTAssertEqual(canonical(linked), canonical(folder.path))
        XCTAssertTrue(manager.isModelAvailable(.whisperLocalLarge))
        let info = try XCTUnwrap(manager.preparedModelInfo(for: LocalSTTConfiguration(
            model: .whisperLocalLarge,
            modelIdentifier: LocalSTTModel.whisperLocalLarge.defaultModelIdentifier,
            downloadSource: .huggingFace,
            autoSetup: true
        )))
        XCTAssertEqual(info.storagePath, linked)
        XCTAssertFalse(info.sourceDisplayName.isEmpty)
    }

    func testChoosingTheCacheRootFindsThePreferredVariant() throws {
        let manager = try makeManager()
        let cache = try temporaryDirectory("hub")
        try writeWhisperKitModel("base", below: cache)
        try writeWhisperKitModel("large-v3-v20240930_626MB", below: cache)
        let exact = try writeWhisperKitModel("large-v3", below: cache)

        let linked = try manager.linkExistingModel(.whisperLocalLarge, folder: cache)

        XCTAssertEqual(canonical(linked), canonical(exact.path))
    }

    func testFallsBackToAnyUsableWhisperKitFolder() throws {
        let cache = try temporaryDirectory("hub")
        let other = try writeWhisperKitModel("small", below: cache)
        let found = LocalModelManager.findModelFolder(
            in: cache, preferredName: "large-v3", fileManager: .default,
            isUsable: { FileManager.default.fileExists(atPath: $0 + "/AudioEncoder.mlmodelc") }
        )
        XCTAssertEqual(canonical(found), canonical(other.path))
    }

    func testDeletingALinkedModelKeepsTheOtherAppsFiles() throws {
        let manager = try makeManager()
        let folder = try writeWhisperKitModel("large-v3", below: try temporaryDirectory("hub"))
        try manager.linkExistingModel(.whisperLocalLarge, folder: folder)

        try manager.deleteModelFiles(.whisperLocalLarge)

        XCTAssertFalse(manager.isModelAvailable(.whisperLocalLarge))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: folder.appendingPathComponent("AudioEncoder.mlmodelc/weights/weight.bin").path
        ))
    }

    func testWhisperCppFolderExplainsTheFormat() throws {
        let manager = try makeManager()
        let folder = try temporaryDirectory("ggml")
        try Data([1]).write(to: folder.appendingPathComponent("ggml-large-v3.bin"))

        XCTAssertThrowsError(try manager.linkExistingModel(.whisperLocalLarge, folder: folder)) { error in
            XCTAssertEqual(error as? LocalModelLinkError, .notWhisperKitFolder(foundGGML: true))
        }
        XCTAssertFalse(manager.isModelAvailable(.whisperLocalLarge))
    }

    func testEmptyFolderIsRejected() throws {
        let manager = try makeManager()
        XCTAssertThrowsError(try manager.linkExistingModel(.whisperLocal, folder: try temporaryDirectory("empty"))) {
            XCTAssertEqual($0 as? LocalModelLinkError, .notWhisperKitFolder(foundGGML: false))
        }
    }

    func testIncompleteWhisperKitFolderIsRejected() throws {
        let manager = try makeManager()
        let folder = try writeWhisperKitModel("large-v3", below: try temporaryDirectory("hub"))
        try FileManager.default.removeItem(at: folder.appendingPathComponent("TextDecoder.mlmodelc"))

        XCTAssertThrowsError(try manager.linkExistingModel(.whisperLocalLarge, folder: folder))
    }

    func testOnlyWhisperModelsAcceptAnExistingFolder() throws {
        let manager = try makeManager()
        let folder = try writeWhisperKitModel("large-v3", below: try temporaryDirectory("hub"))
        XCTAssertTrue(LocalSTTModel.whisperLocal.supportsExistingFolder)
        XCTAssertFalse(LocalSTTModel.senseVoiceSmall.supportsExistingFolder)
        XCTAssertThrowsError(try manager.linkExistingModel(.senseVoiceSmall, folder: folder)) {
            XCTAssertEqual($0 as? LocalModelLinkError, .unsupportedModel)
        }
    }
}

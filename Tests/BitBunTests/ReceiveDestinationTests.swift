import AppKit
import UniformTypeIdentifiers
import XCTest
@testable import BitBun

final class ReceiveDestinationTests: XCTestCase {
    func testUniqueURLKeepsOriginalWhenUnused() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let result = ReceiveDestination.uniqueURL(for: "report.pdf", in: folder)
        XCTAssertEqual(result.lastPathComponent, "report.pdf")
    }

    func testUniqueURLAddsCounterWithoutOverwriting() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let existing = folder.appendingPathComponent("report.pdf")
        XCTAssertTrue(FileManager.default.createFile(atPath: existing.path, contents: Data()))

        let result = ReceiveDestination.uniqueURL(for: "report.pdf", in: folder)
        XCTAssertEqual(result.lastPathComponent, "report 2.pdf")
    }

    func testSuggestedNameCannotEscapeDestination() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let result = ReceiveDestination.uniqueURL(for: "../../secret.txt", in: folder)

        XCTAssertEqual(result.deletingLastPathComponent().standardizedFileURL, folder.standardizedFileURL)
        XCTAssertEqual(result.lastPathComponent, "secret.txt")
    }
}

final class TransferItemFileAvailabilityTests: XCTestCase {
    func testCompletedTransferBecomesMissingWithoutBecomingFailed() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let file = folder.appendingPathComponent("received.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertTrue(FileManager.default.createFile(atPath: file.path, contents: Data("ok".utf8)))
        defer { try? FileManager.default.removeItem(at: folder) }

        var transfer = TransferItem(
            name: file.lastPathComponent,
            peerName: "Test Mac",
            direction: .incoming,
            localURL: file,
            fractionCompleted: 1,
            state: .completed
        )

        transfer.refreshLocalFileAvailability()
        XCTAssertEqual(transfer.localFileAvailability, .available)

        try FileManager.default.removeItem(at: file)
        transfer.refreshLocalFileAvailability()

        XCTAssertEqual(transfer.localFileAvailability, .missing)
        XCTAssertEqual(transfer.state, .completed)
    }
}

final class PeerWireMessageTests: XCTestCase {
    func testClipboardTextRoundTripsWithoutChangingContent() throws {
        let text = "第一行\nEmoji 🫶\nlet value = 42"
        let original = PeerWireMessage.clipboardText(text: text)

        let decoded = try PeerWireMessage.decode(original.encoded())

        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.text, text)
    }

    func testAcknowledgementRoundTrips() throws {
        let transferID = UUID()
        let acknowledgement = PeerWireMessage.acknowledgement(for: transferID)

        XCTAssertEqual(try PeerWireMessage.decode(acknowledgement.encoded()), acknowledgement)
    }

    func testOversizedClipboardTextIsRejected() {
        let text = String(repeating: "a", count: PeerWireMessage.maximumTextBytes + 1)

        XCTAssertThrowsError(try PeerWireMessage.clipboardText(text: text).encoded()) { error in
            XCTAssertEqual(error as? PeerWireMessageError, .textTooLarge)
        }
    }

    func testUnknownProtocolVersionIsRejectedBeforeUse() throws {
        let unsupported = PeerWireMessage(
            version: PeerWireMessage.currentVersion + 1,
            id: UUID(),
            kind: .clipboardText,
            text: "hello"
        )
        let data = try JSONEncoder().encode(unsupported)

        XCTAssertThrowsError(try PeerWireMessage.decode(data)) { error in
            XCTAssertEqual(error as? PeerWireMessageError, .unsupportedVersion)
        }
    }

    func testMalformedEnvelopeIsRejected() {
        XCTAssertThrowsError(try PeerWireMessage.decode(Data("{}".utf8)))
    }
}

final class ClipboardImageTests: XCTestCase {
    func testLegacyDiscoveryAndResourceIdentifiersRemainCompatible() {
        let wireName = ResourceWireName(
            id: UUID(),
            kind: .file,
            displayName: "report.pdf"
        )

        XCTAssertEqual(PeerService.serviceType, "anjing-link")
        XCTAssertTrue(wireName.encoded.hasPrefix("anjing-resource-v1."))
    }

    func testResourceWireNameRoundTripsUnicodeDisplayNameAndID() throws {
        let id = UUID()
        let original = ResourceWireName(
            id: id,
            kind: .clipboardImage,
            displayName: "剪贴板图片 🌄.png"
        )

        XCTAssertEqual(ResourceWireName.decode(original.encoded), original)
        XCTAssertNil(ResourceWireName.decode("report.png"))
    }

    func testSameNameResourcesReceiveDifferentWireNames() {
        let first = ResourceWireName(id: UUID(), kind: .file, displayName: "report.pdf")
        let second = ResourceWireName(id: UUID(), kind: .file, displayName: "report.pdf")

        XCTAssertNotEqual(first.encoded, second.encoded)
    }

    func testResourceWireNameRejectsPathTraversal() {
        let unsafe = ResourceWireName(id: UUID(), kind: .file, displayName: "../../secret.txt")

        XCTAssertNil(ResourceWireName.decode(unsafe.encoded))
    }

    func testTIFFClipboardImageConvertsToPNG() throws {
        let bitmap = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: 2,
                pixelsHigh: 2,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        let image = NSImage(size: NSSize(width: 2, height: 2))
        image.addRepresentation(bitmap)
        let tiffData = try XCTUnwrap(image.tiffRepresentation)

        let pngData = try XCTUnwrap(
            ClipboardImageEncoder.pngData(
                from: tiffData,
                typeIdentifier: UTType.tiff.identifier
            )
        )

        XCTAssertEqual(Array(pngData.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
    }
}

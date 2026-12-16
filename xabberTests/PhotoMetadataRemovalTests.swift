import XCTest
import ImageIO
import UniformTypeIdentifiers
@testable import xabber

final class PhotoMetadataRemovalTests: XCTestCase {

    // MARK: - JPEG

    func testJPEGStripsGPSAndCameraMetadataButKeepsOrientationAndScanData() throws {
        let original = try makeJPEG(orientation: 6)
        let cleaned = PhotoMetadataSanitizer.strippingMetadata(from: original)
        XCTAssertNotEqual(cleaned, original)

        let properties = try imageProperties(cleaned)
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        XCTAssertNil(tiff?[kCGImagePropertyTIFFMake])
        XCTAssertNil(tiff?[kCGImagePropertyTIFFModel])
        XCTAssertEqual(properties[kCGImagePropertyOrientation] as? Int, 6)

        // Pixel data must not be recompressed: entropy-coded data stays byte-identical.
        XCTAssertEqual(jpegScanData(original), jpegScanData(cleaned))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(cleaned as CFData, nil))
        XCTAssertEqual(CGImageSourceGetCount(source), 1)
    }

    func testStrippedJPEGIsStableOnRepeatedSanitizing() throws {
        // ImageIO always writes an EXIF APP1 and a Photoshop APP13 segment, so a freshly
        // encoded JPEG still changes on the first pass. The second pass must be a no-op.
        let original = try makeJPEG(orientation: nil, includeMetadata: false)
        let cleaned = PhotoMetadataSanitizer.strippingMetadata(from: original)
        XCTAssertEqual(PhotoMetadataSanitizer.strippingMetadata(from: cleaned), cleaned)
        XCTAssertEqual(jpegScanData(original), jpegScanData(cleaned))
    }

    func testMalformedJPEGIsReturnedUnchanged() {
        let data = Data([0xFF, 0xD8, 0xE1, 0x00])
        XCTAssertEqual(PhotoMetadataSanitizer.strippingMetadata(from: data), data)
    }

    // MARK: - PNG

    func testPNGDropsMetadataChunksAndKeepsColorProfileAndImageChunks() {
        var png = pngSignature()
        png += pngChunk("IHDR", Array(repeating: 0, count: 13))
        png += pngChunk("iCCP", Array("profile".utf8))
        png += pngChunk("eXIf", Array("exif-bytes".utf8))
        png += pngChunk("tEXt", Array("Description\0secret".utf8))
        png += pngChunk("iTXt", Array("XML:com.adobe.xmp\0...".utf8))
        png += pngChunk("IDAT", [1, 2, 3, 4])
        png += pngChunk("IEND", [])
        let original = Data(png)

        let cleaned = PhotoMetadataSanitizer.strippingMetadata(from: original)
        XCTAssertEqual(pngChunkTypes(cleaned), ["IHDR", "iCCP", "IDAT", "IEND"])
        XCTAssertNotEqual(cleaned, original)
    }

    func testPNGWithoutMetadataChunksIsReturnedUnchanged() {
        var png = pngSignature()
        png += pngChunk("IHDR", Array(repeating: 0, count: 13))
        png += pngChunk("IDAT", [1, 2, 3, 4])
        png += pngChunk("IEND", [])
        let original = Data(png)
        XCTAssertEqual(PhotoMetadataSanitizer.strippingMetadata(from: original), original)
    }

    // MARK: - WebP

    func testWebPDropsEXIFAndXMPChunksAndClearsContainerFlags() {
        var webp = Data()
        webp += webpChunk("VP8X", [UInt8(0x20 | 0x08 | 0x04), 0, 0, 0, 0, 0, 0, 0, 0, 0])
        webp += webpChunk("ICCP", Array("icc".utf8))
        webp += webpChunk("EXIF", Array("exif".utf8))
        webp += webpChunk("XMP ", Array("xmp".utf8))
        webp += webpChunk("VP8 ", [9, 9, 9])
        let original = riffContainer(chunks: webp)

        let cleaned = PhotoMetadataSanitizer.strippingMetadata(from: original)
        let types = webpChunkTypes(cleaned)
        XCTAssertEqual(types, ["VP8X", "ICCP", "VP8 "])

        let bytes = [UInt8](cleaned)
        // VP8X payload starts after RIFF header (12) + chunk header (8).
        XCTAssertEqual(bytes[20] & 0x0C, 0, "EXIF and XMP flags must be cleared")
        XCTAssertEqual(bytes[20] & 0x20, 0x20, "ICC flag must be kept")
        let riffSize = Int(bytes[4]) | Int(bytes[5]) << 8 | Int(bytes[6]) << 16 | Int(bytes[7]) << 24
        XCTAssertEqual(riffSize, cleaned.count - 8)
    }

    // MARK: - Pass-through formats

    func testUnsupportedFormatsAreReturnedUnchanged() {
        let gif = Data("GIF89a-secret-location".utf8)
        XCTAssertEqual(PhotoMetadataSanitizer.strippingMetadata(from: gif), gif)
        let heic = Data([0, 0, 0, 24]) + Data("ftypheic....".utf8)
        XCTAssertEqual(PhotoMetadataSanitizer.strippingMetadata(from: heic), heic)
        XCTAssertEqual(PhotoMetadataSanitizer.strippingMetadata(from: Data()), Data())
    }

    // MARK: - Setting

    func testPhotoMetadataRemovalSettingDefaultsToEnabledAndPersistsChoice() {
        let defaults = UserDefaults(suiteName: CredentialsManager.uniqueAccessGroup())
        let key = SettingManager.photoMetadataRemovalKey
        let previous = defaults?.object(forKey: key)
        defer {
            if let previous { defaults?.set(previous, forKey: key) } else { defaults?.removeObject(forKey: key) }
        }
        defaults?.removeObject(forKey: key)
        XCTAssertTrue(SettingManager.shared.isPhotoMetadataRemovalEnabled)
        SettingManager.shared.setPhotoMetadataRemovalEnabled(false)
        XCTAssertFalse(SettingManager.shared.isPhotoMetadataRemovalEnabled)
        SettingManager.shared.setPhotoMetadataRemovalEnabled(true)
        XCTAssertTrue(SettingManager.shared.isPhotoMetadataRemovalEnabled)
    }

    // MARK: - Attachment preparation wiring

    func testPreparedImageDataIsStrippedWhenSettingEnabled() throws {
        let original = try makeJPEG(orientation: 3)
        let file = try makePreparedFile(content: .data(original), mediaType: "image/jpeg", strip: true)
        let written = try Data(contentsOf: file.localFileURL)
        let properties = try imageProperties(written)
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary])
        XCTAssertEqual(properties[kCGImagePropertyOrientation] as? Int, 3)
    }

    func testPreparedImageDataKeepsMetadataWhenSettingDisabled() throws {
        let original = try makeJPEG(orientation: 3)
        let file = try makePreparedFile(content: .data(original), mediaType: "image/jpeg", strip: false)
        let written = try Data(contentsOf: file.localFileURL)
        XCTAssertEqual(written, original)
    }

    func testPreparedImageFileIsStrippedWithoutTouchingSource() throws {
        let original = try makeJPEG(orientation: nil)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceURL = directory.appendingPathComponent("source.jpg")
        try original.write(to: sourceURL)

        let file = try makePreparedFile(content: .file(sourceURL), mediaType: "image/jpeg", strip: true)
        let written = try Data(contentsOf: file.localFileURL)
        XCTAssertNil(try imageProperties(written)[kCGImagePropertyGPSDictionary])
        XCTAssertEqual(try Data(contentsOf: sourceURL), original, "Source asset must stay untouched")
    }

    func testPreparedVideoIsNotRewritten() throws {
        let video = Data("....ftypqt  video-bytes".utf8)
        let file = try makePreparedFile(content: .data(video), mediaType: "video/quicktime", strip: true)
        XCTAssertEqual(try Data(contentsOf: file.localFileURL), video)
    }

    // MARK: - Fixtures

    private func makePreparedFile(
        content: ChatAttachmentLoadedMediaContent,
        mediaType: String,
        strip: Bool
    ) throws -> AttachmentPreparedFile {
        let writer = ChatAttachmentMediaPreparationFileWriter(
            outputDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
            shouldStripPhotoMetadata: { strip }
        )
        let media = ChatAttachmentLoadedMedia(
            content: content,
            referenceURL: URL(string: "file:///tmp/reference")!,
            filename: "photo",
            mediaType: mediaType,
            mediaKind: mediaType.hasPrefix("video/") ? .video : .image,
            dimensions: nil,
            duration: nil
        )
        return try writer.makePreparedFile(from: media)
    }

    private func makeJPEG(orientation: Int?, includeMetadata: Bool = true) throws -> Data {
        let context = CGContext(
            data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        let image = context.makeImage()!

        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        var properties: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.9]
        if includeMetadata {
            properties[kCGImagePropertyGPSDictionary] = [
                kCGImagePropertyGPSLatitude: 55.75,
                kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 37.61,
                kCGImagePropertyGPSLongitudeRef: "E"
            ]
            properties[kCGImagePropertyTIFFDictionary] = [
                kCGImagePropertyTIFFMake: "Apple",
                kCGImagePropertyTIFFModel: "iPhone 16 Pro"
            ]
        }
        if let orientation {
            properties[kCGImagePropertyOrientation] = orientation
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func imageProperties(_ data: Data) throws -> [CFString: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    private func jpegScanData(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        var index = 2
        while index + 3 < bytes.count {
            guard bytes[index] == 0xFF else { return nil }
            let marker = bytes[index + 1]
            if marker == 0xDA { return data.advanced(by: index) }
            let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            index += 2 + length
        }
        return nil
    }

    private func pngSignature() -> [UInt8] { [137, 80, 78, 71, 13, 10, 26, 10] }

    private func pngChunk(_ type: String, _ payload: [UInt8]) -> [UInt8] {
        var chunk = [UInt8]()
        chunk += withBigEndian(UInt32(payload.count))
        chunk += Array(type.utf8)
        chunk += payload
        chunk += [0, 0, 0, 0] // CRC is irrelevant for container-level stripping.
        return chunk
    }

    private func pngChunkTypes(_ data: Data) -> [String] {
        let bytes = [UInt8](data)
        var types = [String]()
        var index = 8
        while index + 12 <= bytes.count {
            let length = Int(bytes[index]) << 24 | Int(bytes[index + 1]) << 16 | Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            types.append(String(decoding: bytes[(index + 4)..<(index + 8)], as: UTF8.self))
            index += 12 + length
        }
        return types
    }

    private func webpChunk(_ fourCC: String, _ payload: [UInt8]) -> Data {
        var chunk = Data(fourCC.utf8)
        let size = UInt32(payload.count)
        chunk += [UInt8(size & 0xFF), UInt8((size >> 8) & 0xFF), UInt8((size >> 16) & 0xFF), UInt8((size >> 24) & 0xFF)]
        chunk += payload
        if payload.count % 2 == 1 { chunk += [0] }
        return chunk
    }

    private func riffContainer(chunks: Data) -> Data {
        var data = Data("RIFF".utf8)
        let size = UInt32(chunks.count + 4)
        data += [UInt8(size & 0xFF), UInt8((size >> 8) & 0xFF), UInt8((size >> 16) & 0xFF), UInt8((size >> 24) & 0xFF)]
        data += Data("WEBP".utf8)
        data += chunks
        return data
    }

    private func webpChunkTypes(_ data: Data) -> [String] {
        let bytes = [UInt8](data)
        var types = [String]()
        var index = 12
        while index + 8 <= bytes.count {
            let type = String(decoding: bytes[index..<(index + 4)], as: UTF8.self)
            let size = Int(bytes[index + 4]) | Int(bytes[index + 5]) << 8 | Int(bytes[index + 6]) << 16 | Int(bytes[index + 7]) << 24
            types.append(type)
            index += 8 + size + (size % 2)
        }
        return types
    }

    private func withBigEndian(_ value: UInt32) -> [UInt8] {
        [UInt8((value >> 24) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
    }
}

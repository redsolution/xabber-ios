import Foundation

/// Removes location and camera metadata from photo containers without touching pixel data.
///
/// JPEG, PNG and WebP are cleaned at the container level: no recompression happens and the
/// color profile is kept. The JPEG EXIF orientation tag is preserved so photos keep their
/// rotation. HEIC, AVIF, GIF and video payloads are returned unchanged. Malformed input is
/// returned unchanged as well — stripping must never break sending.
enum PhotoMetadataSanitizer {
    static func strippingMetadata(from data: Data) -> Data {
        let bytes = [UInt8](data)
        if bytes.starts(with: [0xFF, 0xD8]) {
            return stripJPEG(data, bytes: bytes)
        }
        if bytes.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) {
            return stripPNG(data, bytes: bytes)
        }
        if bytes.count >= 12,
           bytes[0...3] == Array("RIFF".utf8)[0...3],
           bytes[8...11] == Array("WEBP".utf8)[0...3] {
            return stripWebP(data, bytes: bytes)
        }
        return data
    }

    // MARK: - JPEG

    private static let exifHeader = Array("Exif\0\0".utf8)
    private static let xmpHeader = Array("http://ns.adobe.com/xap/1.0/\0".utf8)
    private static let xmpExtensionHeader = Array("http://ns.adobe.com/xmp/extension/\0".utf8)

    private static func stripJPEG(_ data: Data, bytes: [UInt8]) -> Data {
        var out = Data([0xFF, 0xD8])
        var index = 2
        var changed = false

        while index < bytes.count {
            guard index + 1 < bytes.count, bytes[index] == 0xFF else { return data }
            let marker = bytes[index + 1]
            if marker == 0xDA || marker == 0xD9 { // Scan data or end of image: copy verbatim.
                out.append(contentsOf: bytes[index...])
                return out
            }
            if marker == 0x01 || (0xD0...0xD7).contains(marker) { // Standalone markers.
                out.append(contentsOf: bytes[index...index + 1])
                index += 2
                continue
            }
            guard index + 3 < bytes.count else { return data }
            let length = Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            guard length >= 2, index + 2 + length <= bytes.count else { return data }
            let payload = Array(bytes[(index + 4)..<(index + 2 + length)])

            if marker == 0xE1 { // APP1: EXIF or XMP.
                if payload.starts(with: exifHeader) {
                    changed = true
                    if let orientation = exifOrientation(payload) {
                        out.append(contentsOf: minimalExifSegment(orientation: orientation))
                    }
                    index += 2 + length
                    continue
                }
                if payload.starts(with: xmpHeader) || payload.starts(with: xmpExtensionHeader) {
                    changed = true
                    index += 2 + length
                    continue
                }
            }
            if marker == 0xED || marker == 0xFE { // APP13 (Photoshop/IPTC) and COM.
                changed = true
                index += 2 + length
                continue
            }

            out.append(contentsOf: bytes[index..<(index + 2 + length)])
            index += 2 + length
        }
        return data // No scan data found: treat as malformed.
    }

    private static func exifOrientation(_ payload: [UInt8]) -> UInt16? {
        let tiff = Array(payload.dropFirst(exifHeader.count))
        guard tiff.count >= 8 else { return nil }
        let littleEndian = tiff[0] == 0x49 && tiff[1] == 0x49
        let bigEndian = tiff[0] == 0x4D && tiff[1] == 0x4D
        guard littleEndian || bigEndian else { return nil }

        func u16(_ offset: Int) -> Int? {
            guard offset >= 0, offset + 2 <= tiff.count else { return nil }
            return littleEndian
                ? Int(tiff[offset]) | Int(tiff[offset + 1]) << 8
                : Int(tiff[offset]) << 8 | Int(tiff[offset + 1])
        }
        func u32(_ offset: Int) -> Int? {
            guard offset >= 0, offset + 4 <= tiff.count else { return nil }
            if littleEndian {
                return Int(tiff[offset]) | Int(tiff[offset + 1]) << 8
                    | Int(tiff[offset + 2]) << 16 | Int(tiff[offset + 3]) << 24
            }
            return Int(tiff[offset]) << 24 | Int(tiff[offset + 1]) << 16
                | Int(tiff[offset + 2]) << 8 | Int(tiff[offset + 3])
        }

        guard u16(2) == 42, let ifdOffset = u32(4), let entryCount = u16(ifdOffset) else { return nil }
        var entry = ifdOffset + 2
        for _ in 0..<entryCount {
            guard let tag = u16(entry), entry + 12 <= tiff.count else { return nil }
            if tag == 0x0112, let value = u16(entry + 8) {
                return UInt16(clamping: value)
            }
            entry += 12
        }
        return nil
    }

    /// A minimal EXIF APP1 segment carrying only the orientation tag (little-endian TIFF).
    private static func minimalExifSegment(orientation: UInt16) -> [UInt8] {
        var tiff = [UInt8]()
        tiff += [0x49, 0x49, 0x2A, 0x00]             // Little-endian TIFF header.
        tiff += [0x08, 0x00, 0x00, 0x00]             // IFD0 offset.
        tiff += [0x01, 0x00]                         // One IFD entry.
        tiff += [0x12, 0x01]                         // Tag 0x0112 Orientation.
        tiff += [0x03, 0x00]                         // Type SHORT.
        tiff += [0x01, 0x00, 0x00, 0x00]             // Count 1.
        tiff += [UInt8(orientation & 0xFF), UInt8(orientation >> 8), 0x00, 0x00]
        tiff += [0x00, 0x00, 0x00, 0x00]             // No next IFD.
        let payload = exifHeader + tiff
        let length = payload.count + 2
        return [0xFF, 0xE1, UInt8(length >> 8), UInt8(length & 0xFF)] + payload
    }

    // MARK: - PNG

    private static let pngMetadataChunks: Set<String> = ["eXIf", "tEXt", "zTXt", "iTXt"]

    private static func stripPNG(_ data: Data, bytes: [UInt8]) -> Data {
        var out = Data(bytes[0..<8])
        var index = 8
        var changed = false

        while index + 8 <= bytes.count {
            let length = Int(bytes[index]) << 24 | Int(bytes[index + 1]) << 16
                | Int(bytes[index + 2]) << 8 | Int(bytes[index + 3])
            guard length >= 0, index + 12 + length <= bytes.count else { return data }
            let type = String(decoding: bytes[(index + 4)..<(index + 8)], as: UTF8.self)
            if pngMetadataChunks.contains(type) {
                changed = true
            } else {
                out.append(contentsOf: bytes[index..<(index + 12 + length)])
            }
            index += 12 + length
        }
        return changed ? out : data
    }

    // MARK: - WebP

    private static func stripWebP(_ data: Data, bytes: [UInt8]) -> Data {
        var out = Data(bytes[0..<12])
        var index = 12
        var changed = false

        while index + 8 <= bytes.count {
            let type = String(decoding: bytes[index..<(index + 4)], as: UTF8.self)
            let size = Int(bytes[index + 4]) | Int(bytes[index + 5]) << 8
                | Int(bytes[index + 6]) << 16 | Int(bytes[index + 7]) << 24
            let paddedSize = size + (size % 2)
            guard index + 8 + paddedSize <= bytes.count else { return data }

            if type == "EXIF" || type == "XMP " {
                changed = true
            } else {
                var chunk = Array(bytes[index..<(index + 8 + paddedSize)])
                if type == "VP8X", size >= 1 {
                    chunk[8] &= 0xF3 // Clear EXIF (0x08) and XMP (0x04) flags, keep ICC/alpha/animation.
                }
                out.append(contentsOf: chunk)
            }
            index += 8 + paddedSize
        }

        guard changed else { return data }
        let riffSize = UInt32(out.count - 8)
        out.replaceSubrange(4..<8, with: [
            UInt8(riffSize & 0xFF), UInt8((riffSize >> 8) & 0xFF),
            UInt8((riffSize >> 16) & 0xFF), UInt8((riffSize >> 24) & 0xFF)
        ])
        return out
    }
}

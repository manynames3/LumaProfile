import Foundation

/// Small, strict reader for ICC profile tag tables and the `vcgt`
/// (video card gamma) calibration curve that macOS loads into a display.
public enum ICCProfileEditor {
    public enum EditError: Error, Equatable, CustomStringConvertible {
        case malformed(String)

        public var description: String {
            switch self {
            case .malformed(let reason): "The colour profile could not be read: \(reason)"
            }
        }
    }

    public struct Tag: Equatable, Sendable {
        public var signature: String
        public var offset: Int
        public var size: Int
    }

    public static let videoCardGammaSignature = "vcgt"
    public static let descriptionSignature = "desc"

    public static func tags(in data: Data) throws -> [Tag] {
        let bytes = [UInt8](data)
        guard bytes.count >= 132 else { throw EditError.malformed("shorter than an ICC header") }
        guard String(decoding: bytes[36..<40], as: UTF8.self) == "acsp" else {
            throw EditError.malformed("missing the 'acsp' signature")
        }
        let count = readUInt32(bytes, 128)
        guard count <= 1_000, 132 + count * 12 <= bytes.count else {
            throw EditError.malformed("impossible tag count \(count)")
        }
        return try (0..<count).map { index in
            let entry = 132 + index * 12
            let tag = Tag(
                signature: String(decoding: bytes[entry..<entry + 4], as: UTF8.self),
                offset: readUInt32(bytes, entry + 4),
                size: readUInt32(bytes, entry + 8)
            )
            guard tag.offset >= 132, tag.size >= 8, tag.offset + tag.size <= bytes.count else {
                throw EditError.malformed("tag '\(tag.signature)' points outside the file")
            }
            return tag
        }
    }

    public static func hasTag(_ signature: String, in data: Data) -> Bool {
        (try? tags(in: data))?.contains { $0.signature == signature } ?? false
    }

    public static func tagData(_ signature: String, in data: Data) throws -> Data? {
        guard let tag = try tags(in: data).first(where: { $0.signature == signature }) else { return nil }
        return Data(data[data.startIndex + tag.offset ..< data.startIndex + tag.offset + tag.size])
    }

    /// The profile's `vcgt` curves as 256 samples per channel (red, green,
    /// blue, 0...1), or nil when there is no `vcgt` tag. Table and formula
    /// forms are both read.
    public static func videoCardCurves(in data: Data) throws -> [[Double]]? {
        guard let tag = try tagData(videoCardGammaSignature, in: data) else { return nil }
        let bytes = [UInt8](tag)
        guard bytes.count >= 12 else { throw EditError.malformed("vcgt tag is truncated") }
        let type = readUInt32(bytes, 8)
        switch type {
        case 0:
            guard bytes.count >= 18 else { throw EditError.malformed("vcgt table header is truncated") }
            let channels = readUInt16(bytes, 12)
            let count = readUInt16(bytes, 14)
            let size = readUInt16(bytes, 16)
            guard channels == 1 || channels == 3, count >= 2, size == 1 || size == 2,
                  18 + channels * count * size <= bytes.count
            else { throw EditError.malformed("vcgt table has an unsupported layout") }
            let table: [[Double]] = (0..<channels).map { channel in
                (0..<count).map { index in
                    let position = 18 + (channel * count + index) * size
                    return size == 2 ? Double(readUInt16(bytes, position)) / 65_535 : Double(bytes[position]) / 255
                }
            }
            let full = channels == 3 ? table : [table[0], table[0], table[0]]
            return full.map { resample($0, to: 256) }
        case 1:
            guard bytes.count >= 12 + 36 else { throw EditError.malformed("vcgt formula is truncated") }
            return (0..<3).map { channel in
                let base = 12 + channel * 12
                let gamma = Double(readUInt32(bytes, base)) / 65_536
                let minimum = Double(readUInt32(bytes, base + 4)) / 65_536
                let maximum = Double(readUInt32(bytes, base + 8)) / 65_536
                return (0..<256).map { minimum + (maximum - minimum) * pow(Double($0) / 255, gamma) }
            }
        default:
            throw EditError.malformed("vcgt type \(type) is unknown")
        }
    }

    private static func resample(_ values: [Double], to count: Int) -> [Double] {
        guard values.count != count else { return values }
        return (0..<count).map { index in
            let position = Double(index) / Double(count - 1) * Double(values.count - 1)
            let lower = Int(position.rounded(.down))
            let upper = min(lower + 1, values.count - 1)
            let fraction = position - Double(lower)
            return values[lower] * (1 - fraction) + values[upper] * fraction
        }
    }

    private static func readUInt32(_ bytes: [UInt8], _ offset: Int) -> Int {
        guard offset >= 0, offset + 4 <= bytes.count else { return 0 }
        return Int(bytes[offset]) << 24 | Int(bytes[offset + 1]) << 16 | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
    }

    private static func readUInt16(_ bytes: [UInt8], _ offset: Int) -> Int {
        guard offset >= 0, offset + 2 <= bytes.count else { return 0 }
        return Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
    }

}

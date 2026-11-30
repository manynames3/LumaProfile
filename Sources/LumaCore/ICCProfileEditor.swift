import Foundation

/// Small, strict reader and rewriter for ICC profile tag tables.
///
/// LumaProfile never ships a profile with a `vcgt` (video card gamma) tag.
/// macOS loads a `vcgt` into the display's video signal every time the
/// profile is set and every time the screen wakes; that is the only way a
/// colour profile can turn a whole screen black. Calibration is folded into
/// the profile's own curves instead (ArgyllCMS `applycal`), so macOS applies
/// it while drawing and the video signal is never touched.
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

    /// Rewrites the profile with `removing` tags dropped and `replacing` tags'
    /// data swapped in. Tags that shared data keep sharing it. The header's
    /// profile ID is cleared because the bytes it hashed have changed.
    public static func rewrite(
        _ data: Data,
        removing: Set<String> = [],
        replacing: [String: Data] = [:]
    ) throws -> Data {
        let bytes = [UInt8](data)
        let kept = try tags(in: data).filter { !removing.contains($0.signature) }

        var output = [UInt8](bytes[0..<128])
        output += bigEndian(UInt32(kept.count))
        output += [UInt8](repeating: 0, count: kept.count * 12)

        var placed: [String: (offset: Int, size: Int)] = [:]  // keyed by source "offset:size" or replacement signature
        var entries: [(signature: String, offset: Int, size: Int)] = []
        func align() { while output.count % 4 != 0 { output.append(0) } }
        align()

        for tag in kept {
            let key: String
            let payload: [UInt8]
            if let replacement = replacing[tag.signature] {
                key = "replace:\(tag.signature)"
                payload = [UInt8](replacement)
            } else {
                key = "\(tag.offset):\(tag.size)"
                payload = Array(bytes[tag.offset ..< tag.offset + tag.size])
            }
            if let existing = placed[key] {
                entries.append((tag.signature, existing.offset, existing.size))
                continue
            }
            align()
            let offset = output.count
            output += payload
            placed[key] = (offset, payload.count)
            entries.append((tag.signature, offset, payload.count))
        }
        align()

        for (index, entry) in entries.enumerated() {
            let position = 132 + index * 12
            output.replaceSubrange(position ..< position + 4, with: Array(entry.signature.utf8.prefix(4)))
            output.replaceSubrange(position + 4 ..< position + 8, with: bigEndian(UInt32(entry.offset)))
            output.replaceSubrange(position + 8 ..< position + 12, with: bigEndian(UInt32(entry.size)))
        }
        output.replaceSubrange(0..<4, with: bigEndian(UInt32(output.count)))
        output.replaceSubrange(84..<100, with: [UInt8](repeating: 0, count: 16))
        return Data(output)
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

    /// An ArgyllCMS `.cal` file holding the given curves (256 samples per
    /// channel), marked as not loadable into a VideoLUT.
    public static func calibrationFile(curves: [[Double]]) -> String {
        var text = """
        CAL

        DESCRIPTOR "Argyll Device Calibration State"
        ORIGINATOR "LumaProfile"
        KEYWORD "DEVICE_CLASS"
        DEVICE_CLASS "DISPLAY"
        KEYWORD "COLOR_REP"
        COLOR_REP "RGB"
        KEYWORD "VIDEO_LUT_CALIBRATION_POSSIBLE"
        VIDEO_LUT_CALIBRATION_POSSIBLE "NO"

        NUMBER_OF_FIELDS 4
        BEGIN_DATA_FORMAT
        RGB_I RGB_R RGB_G RGB_B
        END_DATA_FORMAT

        NUMBER_OF_SETS 256
        BEGIN_DATA

        """
        for index in 0..<256 {
            let values = [Double(index) / 255] + (0..<3).map { min(max(curves[$0][index], 0), 1) }
            text += values.map { String(format: "%.7f", $0) }.joined(separator: " ") + "\n"
        }
        text += "END_DATA\n"
        return text
    }

    /// A copy of an ArgyllCMS `.cal` file, or of a `.ti3` carrying an
    /// embedded calibration table, with that table's
    /// VIDEO_LUT_CALIBRATION_POSSIBLE set to "NO". `colprof` builds display
    /// profiles from the calibration embedded in the `.ti3` (ArgyllCMS 3.5.0
    /// ignores `-Y c:` for displays) and writes no `vcgt` when it is "NO".
    public static func markingNotForVideoLUT(_ text: String) throws -> String {
        var lines = text.components(separatedBy: "\n")
        func trimmed(_ line: String) -> String { line.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let start = lines.firstIndex(where: { trimmed($0) == "CAL" }) else {
            throw EditError.malformed("no calibration table was found")
        }
        let end = lines[start...].firstIndex(where: { trimmed($0) == "END_DATA" }) ?? lines.endIndex
        let table = start ..< end
        if let index = lines[table].firstIndex(where: { trimmed($0).hasPrefix("VIDEO_LUT_CALIBRATION_POSSIBLE") }) {
            lines[index] = "VIDEO_LUT_CALIBRATION_POSSIBLE \"NO\""
            return lines.joined(separator: "\n")
        }
        guard let index = lines[table].firstIndex(where: { trimmed($0).hasPrefix("NUMBER_OF_FIELDS") }) else {
            throw EditError.malformed("the calibration table has no data")
        }
        lines.insert(contentsOf: [
            "KEYWORD \"VIDEO_LUT_CALIBRATION_POSSIBLE\"",
            "VIDEO_LUT_CALIBRATION_POSSIBLE \"NO\"",
        ], at: index)
        return lines.joined(separator: "\n")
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

    private static func bigEndian(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
    }
}

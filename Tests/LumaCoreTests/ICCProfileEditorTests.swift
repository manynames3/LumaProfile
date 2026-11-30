import Foundation
import Testing
@testable import LumaCore

/// Synthetic ICC-shaped profile (not a usable colour profile): an 'acsp'
/// header, a desc tag, two TRC tags sharing one curve, and a table vcgt with
/// two 16-bit entries per channel ending at `curveEnd`.
private func syntheticProfile(curveEnd: UInt16 = 63_000) -> Data {
    func be32(_ value: Int) -> [UInt8] { [UInt8(value >> 24 & 0xFF), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)] }
    var header = [UInt8](repeating: 0, count: 128)
    header.replaceSubrange(36..<40, with: Array("acsp".utf8))
    header.replaceSubrange(12..<16, with: Array("mntr".utf8))
    header.replaceSubrange(84..<100, with: [UInt8](repeating: 0xAB, count: 16)) // a stale profile ID

    let description = Array("desc".utf8) + [0, 0, 0, 0] + be32(8) + Array("Display\0".utf8)
    let curve = Array("curv".utf8) + [0, 0, 0, 0] + be32(1) + [0x02, 0x33]
    var vcgt = Array("vcgt".utf8) + [0, 0, 0, 0] + be32(0) + [0, 3, 0, 2, 0, 2]
    for _ in 0..<3 { vcgt += [0, 0, UInt8(curveEnd >> 8), UInt8(curveEnd & 0xFF)] }

    let tableSize = 4 + 4 * 12
    var offset = 128 + tableSize
    var body: [UInt8] = []
    var entries: [(String, Int, Int)] = []
    for (signature, payload) in [("desc", description), ("rTRC", curve), ("vcgt", vcgt)] {
        while (offset + body.count) % 4 != 0 { body.append(0) }
        entries.append((signature, offset + body.count, payload.count))
        body += payload
    }
    entries.insert(("gTRC", entries[1].1, entries[1].2), at: 2) // shares rTRC's data
    var bytes = header + be32(entries.count)
    for entry in entries { bytes += Array(entry.0.utf8) + be32(entry.1) + be32(entry.2) }
    bytes += body
    bytes.replaceSubrange(0..<4, with: be32(bytes.count))
    return Data(bytes)
}

@Suite
struct ICCProfileEditorTests {
    @Test
    func readsTagsAndVideoCardCurves() throws {
        let profile = syntheticProfile()
        #expect(try ICCProfileEditor.tags(in: profile).map(\.signature) == ["desc", "rTRC", "gTRC", "vcgt"])
        #expect(ICCProfileEditor.hasTag("vcgt", in: profile))
        let curves = try #require(try ICCProfileEditor.videoCardCurves(in: profile))
        #expect(curves.count == 3 && curves.allSatisfy { $0.count == 256 })
        #expect(abs(curves[0][255] - 63_000.0 / 65_535) < 1e-9)
        #expect(curves[2][0] == 0)
    }

    @Test
    func removingVideoCardCurveKeepsOtherTagsAndSharing() throws {
        let profile = syntheticProfile()
        let rewritten = try ICCProfileEditor.rewrite(profile, removing: ["vcgt"])
        let tags = try ICCProfileEditor.tags(in: rewritten)
        #expect(tags.map(\.signature) == ["desc", "rTRC", "gTRC"])
        #expect(!ICCProfileEditor.hasTag("vcgt", in: rewritten))
        #expect(tags[1].offset == tags[2].offset)
        #expect(try ICCProfileEditor.tagData("desc", in: rewritten) == ICCProfileEditor.tagData("desc", in: profile))
        #expect(try ICCProfileEditor.tagData("gTRC", in: rewritten) == ICCProfileEditor.tagData("rTRC", in: profile))
        let bytes = [UInt8](rewritten)
        let declared = Int(bytes[0]) << 24 | Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
        #expect(declared == bytes.count)
        #expect(bytes[84..<100].allSatisfy { $0 == 0 })
        #expect(tags.allSatisfy { $0.offset % 4 == 0 })
    }

    @Test
    func replacingATagSwapsItsData() throws {
        let profile = syntheticProfile()
        let newDescription = Data(Array("desc".utf8) + [0, 0, 0, 0, 0, 0, 0, 4] + Array("New\0".utf8))
        let rewritten = try ICCProfileEditor.rewrite(profile, replacing: ["desc": newDescription])
        #expect(try ICCProfileEditor.tagData("desc", in: rewritten) == newDescription)
        #expect(ICCProfileEditor.hasTag("vcgt", in: rewritten))
    }

    @Test
    func refusesBytesThatAreNotAProfile() {
        #expect(throws: ICCProfileEditor.EditError.self) { try ICCProfileEditor.tags(in: Data("not a profile".utf8)) }
        #expect(!ICCProfileEditor.hasTag("vcgt", in: Data(repeating: 0, count: 200)))
    }

    @Test
    func calibrationIsMarkedNotForVideoLUT() throws {
        let withFlag = "CAL\n\nKEYWORD \"VIDEO_LUT_CALIBRATION_POSSIBLE\"\nVIDEO_LUT_CALIBRATION_POSSIBLE \"YES\"\n\nNUMBER_OF_FIELDS 4\n"
        let marked = try ICCProfileEditor.markingNotForVideoLUT(withFlag)
        #expect(marked.contains("VIDEO_LUT_CALIBRATION_POSSIBLE \"NO\""))
        #expect(!marked.contains("\"YES\""))

        let withoutFlag = "CAL\n\nKEYWORD \"COLOR_REP\"\nCOLOR_REP \"RGB\"\n\nNUMBER_OF_FIELDS 4\nBEGIN_DATA_FORMAT\n"
        let inserted = try ICCProfileEditor.markingNotForVideoLUT(withoutFlag)
        let lines = inserted.components(separatedBy: "\n")
        let flag = try #require(lines.firstIndex(of: "VIDEO_LUT_CALIBRATION_POSSIBLE \"NO\""))
        #expect(lines[flag - 1] == "KEYWORD \"VIDEO_LUT_CALIBRATION_POSSIBLE\"")
        let fields = try #require(lines.firstIndex(of: "NUMBER_OF_FIELDS 4"))
        #expect(flag < fields)

        #expect(throws: ICCProfileEditor.EditError.self) { try ICCProfileEditor.markingNotForVideoLUT("CAL\n") }
        #expect(throws: ICCProfileEditor.EditError.self) { try ICCProfileEditor.markingNotForVideoLUT("CTI3\nNUMBER_OF_FIELDS 4\n") }
    }

    @Test
    func measurementFileMarksOnlyItsCalibrationTable() throws {
        // Synthetic two-table .ti3 shape: measurement table, then embedded CAL.
        let ti3 = """
        CTI3
        KEYWORD "VIDEO_LUT_CALIBRATION_POSSIBLE"
        VIDEO_LUT_CALIBRATION_POSSIBLE "YES"
        NUMBER_OF_FIELDS 7
        BEGIN_DATA
        1 0 0 0 0 0 0
        END_DATA
        CAL
        KEYWORD "DEVICE_CLASS"
        DEVICE_CLASS "DISPLAY"
        NUMBER_OF_FIELDS 4
        BEGIN_DATA
        0 0 0 0
        END_DATA
        """
        let marked = try ICCProfileEditor.markingNotForVideoLUT(ti3).components(separatedBy: "\n")
        #expect(marked[2] == "VIDEO_LUT_CALIBRATION_POSSIBLE \"YES\"")
        let calStart = try #require(marked.firstIndex(of: "CAL"))
        let flag = try #require(marked.firstIndex(of: "VIDEO_LUT_CALIBRATION_POSSIBLE \"NO\""))
        #expect(flag > calStart)
        #expect(marked[flag + 1] == "NUMBER_OF_FIELDS 4")
    }

    @Test
    func calibrationFileHoldsTheCurves() {
        var curves: [[Double]] = []
        for channel in 0..<3 {
            let scale = 0.9 + 0.01 * Double(channel)
            curves.append((0..<256).map { (index: Int) -> Double in Double(index) / 255 * scale })
        }
        let text = ICCProfileEditor.calibrationFile(curves: curves)
        #expect(text.contains("VIDEO_LUT_CALIBRATION_POSSIBLE \"NO\""))
        #expect(text.contains("NUMBER_OF_SETS 256"))
        #expect(text.contains("1.0000000 0.9000000 0.9100000 0.9200000"))
    }

    @Test
    func identityVideoCurveIsSimplyRemoved() async throws {
        let identity = syntheticProfile(curveEnd: 65_535)
        let converted = try #require(try await VideoSignalFreeProfile.converted(
            identity,
            workingDirectory: FileManager.default.temporaryDirectory
        ) { _, _ in Issue.record("applycal is not needed for an identity curve") })
        #expect(!ICCProfileEditor.hasTag("vcgt", in: converted))
        #expect(try await VideoSignalFreeProfile.converted(
            converted,
            workingDirectory: FileManager.default.temporaryDirectory
        ) { _, _ in } == nil)
    }
}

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
    func refusesBytesThatAreNotAProfile() {
        #expect(throws: ICCProfileEditor.EditError.self) { try ICCProfileEditor.tags(in: Data("not a profile".utf8)) }
        #expect(!ICCProfileEditor.hasTag("vcgt", in: Data(repeating: 0, count: 200)))
    }

    @Test
    func profilesWithSaneOrNoCurvesAreSafe() {
        #expect(VideoCurveSafety.validate(syntheticProfile(curveEnd: 63_000)) == .safe(warnings: []))
        #expect(VideoCurveSafety.validate(syntheticProfile(curveEnd: 65_535)) == .safe(warnings: []))
        #expect(VideoCurveSafety.validate(Data(repeating: 0, count: 300)).isSafe) // not an ICC tag table: nothing to load
    }

    @Test
    func darkCurvesAreRefused() {
        #expect(!VideoCurveSafety.validate(syntheticProfile(curveEnd: 0)).isSafe)
        #expect(!VideoCurveSafety.validate(syntheticProfile(curveEnd: 30_000)).isSafe) // ends at 0.46
        let warned = VideoCurveSafety.validate(syntheticProfile(curveEnd: 52_000)) // ends at 0.79
        guard case .safe(let warnings) = warned else { Issue.record("0.79 white should be allowed"); return }
        #expect(warnings.count == 3)
    }

    @Test
    func curveShapesThatCouldDarkenAScreenAreRefused() {
        let ramp = (0..<256).map { Double($0) / 255 }
        #expect(VideoCurveSafety.validate(curves: [ramp, ramp, ramp]) == .safe(warnings: []))
        let backwards = ramp.reversed().map { $0 }
        #expect(!VideoCurveSafety.validate(curves: [ramp, backwards, ramp]).isSafe)
        let lifted = ramp.map { 0.2 + 0.8 * $0 }
        #expect(!VideoCurveSafety.validate(curves: [lifted, ramp, ramp]).isSafe)
        let sagging = ramp.map { pow($0, 4) }
        #expect(!VideoCurveSafety.validate(curves: [ramp, ramp, sagging]).isSafe)
        #expect(!VideoCurveSafety.validate(curves: [ramp, ramp]).isSafe)
        #expect(!VideoCurveSafety.validate(curves: [ramp, ramp, [Double.nan, 1]]).isSafe)
    }

    @Test
    func argyllTemporaryCopiesAreRefused() {
        var data = syntheticProfile()
        data.append(Data("Dispwin Temp".utf8))
        #expect(!VideoCurveSafety.validate(data).isSafe)
    }

    @Test
    func darknessReadBack() {
        #expect(VideoCurveSafety.isDark(endValues: [0, 0, 0]))
        #expect(VideoCurveSafety.isDark(endValues: [0.3, 0.3, 0.3]))
        #expect(!VideoCurveSafety.isDark(endValues: [0.968, 0.963, 0.936]))
        #expect(!VideoCurveSafety.isDark(endValues: [0.3, 0.9, 0.3]))
        #expect(!VideoCurveSafety.isDark(endValues: []))
    }
}

@Suite
struct WakeRepairTests {
    @Test
    func onlyAnEntirelyBlackCurveCountsAsStuck() {
        let zero = [Float](repeating: 0, count: 256)
        #expect(WakeRepair.isStuck(red: zero, green: zero, blue: zero))
        let ramp = (0..<256).map { Float($0) / 255 }
        #expect(!WakeRepair.isStuck(red: ramp, green: ramp, blue: ramp))
        // Mid-fade (macOS dimming a screen) is not stuck.
        let fading = ramp.map { $0 * 0.3 }
        #expect(!WakeRepair.isStuck(red: fading, green: fading, blue: fading))
        #expect(!WakeRepair.isStuck(red: zero, green: zero, blue: ramp))
        #expect(!WakeRepair.isStuck(red: [], green: [], blue: []))
        #expect(!WakeRepair.isStuck(red: zero, green: zero, blue: Array(zero.prefix(10))))
    }
}

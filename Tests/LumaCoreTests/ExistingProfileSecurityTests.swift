import Foundation
import Testing
@testable import LumaCore

/// Synthetic ICC-shaped bytes: a 128-byte header, one tag entry and a
/// table-form vcgt with two entries per channel. Not a complete profile.
private func syntheticProfile(curveEnd: UInt16, description: String = "LumaProfile") -> Data {
    var bytes = [UInt8](repeating: 0, count: 128)
    bytes += [0, 0, 0, 1]                                  // tag count
    bytes += Array("vcgt".utf8) + [0, 0, 0, 144] + [0, 0, 0, 30]
    bytes += Array("vcgt".utf8) + [0, 0, 0, 0] + [0, 0, 0, 0] // signature, reserved, table type
    bytes += [0, 3, 0, 2, 0, 2]                            // 3 channels, 2 entries, 2 bytes
    for _ in 0..<3 { bytes += [0, 0, UInt8(curveEnd >> 8), UInt8(curveEnd & 0xFF)] }
    bytes += Array(description.utf8)
    return Data(bytes)
}

@Suite
struct ExistingProfileSecurityTests {
    @Test
    func classifiesHealthyArgyllTemporaryAndBlackProfiles() {
        #expect(ExistingProfileSecurity.condition(of: syntheticProfile(curveEnd: 61_000)) == .healthy)
        #expect(ExistingProfileSecurity.condition(of: syntheticProfile(curveEnd: 0)) == .blackCurve)
        #expect(ExistingProfileSecurity.condition(of: syntheticProfile(curveEnd: 61_000, description: "Dispwin Temp")) == .argyllTemporaryCopy)
        #expect(ExistingProfileSecurity.condition(of: Data("no vcgt here".utf8)) == .healthy)
    }

    @Test
    func unlocksHealthyProfilesAndQuarantinesDamagedOnes() throws {
        let root = try TestSupport.makeTemporaryDirectory()
        defer {
            if let names = try? FileManager.default.subpathsOfDirectory(atPath: root.path) {
                for name in names {
                    try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: root.appending(path: name).path)
                }
            }
            TestSupport.removeTemporaryDirectory(root)
        }
        let profiles = root.appending(path: "Profiles", directoryHint: .isDirectory)
        let quarantine = root.appending(path: "Quarantine", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: profiles, withIntermediateDirectories: true)
        let good = profiles.appending(path: "Good-0A1B2C3D.icc")
        try syntheticProfile(curveEnd: 61_000).write(to: good)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: good.path)
        try syntheticProfile(curveEnd: 61_000).write(to: profiles.appending(path: "Other Vendor.icc"))
        try syntheticProfile(curveEnd: 0).write(to: profiles.appending(path: "Black-11111111.icc"))
        try syntheticProfile(curveEnd: 0).write(to: profiles.appending(path: "Foreign Black.icc"))
        try syntheticProfile(curveEnd: 61_000, description: "Dispwin Temp").write(to: profiles.appending(path: "Swapped-22222222.icc"))
        try Data("notes".utf8).write(to: profiles.appending(path: "readme.txt"))

        let report = ExistingProfileSecurity.secure(profileDirectory: profiles, quarantineDirectory: quarantine)

        #expect(report.unlocked.map(\.lastPathComponent) == ["Good-0A1B2C3D.icc"])
        #expect(Set(report.quarantined.map(\.lastPathComponent)) == ["Black-11111111.icc", "Swapped-22222222.icc"])
        let goodAttributes = try FileManager.default.attributesOfItem(atPath: good.path)
        #expect(goodAttributes[.immutable] as? Bool == false)
        #expect(!FileManager.default.fileExists(atPath: profiles.appending(path: "Black-11111111.icc").path))
        // Profiles LumaProfile did not make are never touched.
        #expect(FileManager.default.fileExists(atPath: profiles.appending(path: "Foreign Black.icc").path))
        #expect(FileManager.default.fileExists(atPath: profiles.appending(path: "Other Vendor.icc").path))
        #expect(FileManager.default.fileExists(atPath: profiles.appending(path: "readme.txt").path))

        let again = ExistingProfileSecurity.secure(profileDirectory: profiles, quarantineDirectory: quarantine)
        #expect(again.unlocked.isEmpty && again.quarantined.isEmpty)
    }

    @Test
    func movesLegacyProfilesToTheNormalFolderUnlocked() throws {
        let root = try TestSupport.makeTemporaryDirectory()
        defer { TestSupport.removeTemporaryDirectory(root) }
        let home = root.appending(path: "Profiles", directoryHint: .isDirectory)
        let legacy = home.appending(path: "LumaProfile", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        let restored = legacy.appending(path: "DELL-7BCBD64A-r7E89F5A3.icc")
        try syntheticProfile(curveEnd: 61_000).write(to: restored)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: restored.path)
        try syntheticProfile(curveEnd: 61_000).write(to: legacy.appending(path: "VP229-0E80F1A3.icc"))
        try syntheticProfile(curveEnd: 61_000).write(to: home.appending(path: "VP229-0E80F1A3.icc"))

        let report = ProfileHomeMigration.run(from: legacy, to: home, switchDisplays: false)

        #expect(report.problems.isEmpty)
        #expect(Set(report.moved.map(\.lastPathComponent)) == ["DELL-7BCBD64A.icc", "VP229-0E80F1A3-2.icc"])
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        let attributes = try FileManager.default.attributesOfItem(atPath: home.appending(path: "DELL-7BCBD64A.icc").path)
        #expect(attributes[.immutable] as? Bool == false)
        #expect(MacProfileInstaller.isOwnedInstalledCandidate(home.appending(path: "DELL-7BCBD64A.icc"), in: home))
    }
}

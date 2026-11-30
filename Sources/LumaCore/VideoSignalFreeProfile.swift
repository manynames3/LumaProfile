import Foundation

/// Builds and converts profiles so they carry no `vcgt` tag.
///
/// The display's calibration curves are folded into the profile's own tone
/// curves with ArgyllCMS `applycal`. macOS then applies them while drawing,
/// and never loads anything into the display's video signal for a
/// LumaProfile profile, so a LumaProfile profile cannot black out a screen,
/// whatever macOS does when the screen sleeps or wakes.
///
/// Only Foundation and an injected tool runner are used, so the same code is
/// exercised against the real ArgyllCMS tools in CI.
public enum VideoSignalFreeProfile {
    /// Runs an ArgyllCMS tool (by its executable name, e.g. "applycal") with
    /// the given arguments and throws if it fails.
    public typealias ToolRunner = @Sendable (_ tool: String, _ arguments: [String]) async throws -> Void

    public enum ProfileError: Error, Equatable, CustomStringConvertible {
        case stillHasVideoCurve(URL)

        public var description: String {
            switch self {
            case .stillHasVideoCurve(let url):
                "\(url.lastPathComponent) still has a video-card curve (vcgt). LumaProfile will not install it."
            }
        }
    }

    /// Writes a copy of a `.ti3` (or `.cal`) whose embedded calibration
    /// ArgyllCMS will not put into a VideoLUT. Build the profile from this
    /// copy so `colprof` writes no vcgt.
    public static func writeNoVideoLUTCopy(of source: URL, to destination: URL) throws {
        let text = try String(contentsOf: source, encoding: .utf8)
        try ICCProfileEditor.markingNotForVideoLUT(text).write(to: destination, atomically: true, encoding: .utf8)
    }

    /// Folds `calibrationURL` into `colprofOutput` (a profile built from
    /// measurements taken through that calibration) and writes the result,
    /// with no vcgt tag and the original description, to `outputURL`.
    public static func finish(
        colprofOutput: URL,
        calibrationURL: URL,
        outputURL: URL,
        workingDirectory: URL,
        run: ToolRunner
    ) async throws {
        let applied = workingDirectory.appending(path: "applycal-\(UUID().uuidString).icc")
        defer { try? FileManager.default.removeItem(at: applied) }
        try await run("applycal", ["-v", calibrationURL.path, colprofOutput.path, applied.path])
        let original = try Data(contentsOf: colprofOutput)
        let result = try cleaned(try Data(contentsOf: applied), descriptionFrom: original)
        try write(result, to: outputURL)
    }

    /// Returns `profile` converted to carry no vcgt, or nil when it already
    /// has none. Its calibration is kept by folding it into the tone curves.
    public static func converted(
        _ profile: Data,
        workingDirectory: URL,
        run: ToolRunner
    ) async throws -> Data? {
        guard let curves = try ICCProfileEditor.videoCardCurves(in: profile) else { return nil }
        let isIdentity = curves.allSatisfy { channel in
            channel.enumerated().allSatisfy { abs($0.element - Double($0.offset) / 255) < 0.001 }
        }
        if isIdentity {
            return try cleaned(profile, descriptionFrom: profile)
        }
        let id = UUID().uuidString
        let calibration = workingDirectory.appending(path: "vcgt-\(id).cal")
        let input = workingDirectory.appending(path: "in-\(id).icc")
        let applied = workingDirectory.appending(path: "out-\(id).icc")
        defer {
            for url in [calibration, input, applied] { try? FileManager.default.removeItem(at: url) }
        }
        try ICCProfileEditor.calibrationFile(curves: curves).write(to: calibration, atomically: true, encoding: .utf8)
        try profile.write(to: input)
        try await run("applycal", ["-v", calibration.path, input.path, applied.path])
        return try cleaned(try Data(contentsOf: applied), descriptionFrom: profile)
    }

    /// True when the profile file at `url` exists and has no vcgt tag.
    public static func isFree(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url), (try? ICCProfileEditor.tags(in: data)) != nil else { return false }
        return !ICCProfileEditor.hasTag(ICCProfileEditor.videoCardGammaSignature, in: data)
    }

    private static func cleaned(_ data: Data, descriptionFrom original: Data) throws -> Data {
        // applycal appends the calibration file's path to the description;
        // keep the name the user saw.
        var replacing: [String: Data] = [:]
        if let description = try ICCProfileEditor.tagData(ICCProfileEditor.descriptionSignature, in: original) {
            replacing[ICCProfileEditor.descriptionSignature] = description
        }
        let result = try ICCProfileEditor.rewrite(
            data,
            removing: [ICCProfileEditor.videoCardGammaSignature],
            replacing: replacing
        )
        guard !ICCProfileEditor.hasTag(ICCProfileEditor.videoCardGammaSignature, in: result) else {
            throw ICCProfileEditor.EditError.malformed("vcgt survived the rewrite")
        }
        return result
    }

    private static func write(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
        guard isFree(url) else { throw ProfileError.stillHasVideoCurve(url) }
    }
}

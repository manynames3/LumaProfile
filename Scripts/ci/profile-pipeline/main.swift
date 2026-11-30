// CI-only driver: runs LumaCore's VideoSignalFreeProfile code (compiled in
// from Sources/LumaCore) against the real ArgyllCMS tools.
//   main build   <argyll-bin> <calibration.cal> <measurements.ti3> <out.icc> <colprof-model>
//   main migrate <argyll-bin> <in.icc> <out.icc>
import Foundation

let arguments = CommandLine.arguments
let bin = URL(fileURLWithPath: arguments[2], isDirectory: true)

let run: VideoSignalFreeProfile.ToolRunner = { @Sendable tool, toolArguments in
    let process = Process()
    process.executableURL = bin.appending(path: tool)
    process.arguments = toolArguments
    if ProcessInfo.processInfo.environment["PIPELINE_VERBOSE"] == nil {
        process.standardOutput = FileHandle.nullDevice
    }
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        throw NSError(domain: "pipeline", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "\(tool) failed"])
    }
}

let work = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: UUID().uuidString)
try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)

switch arguments[1] {
case "build":
    let calibration = URL(fileURLWithPath: arguments[3])
    let ti3 = URL(fileURLWithPath: arguments[4])
    let output = URL(fileURLWithPath: arguments[5])
    let noVideoLUT = work.appending(path: "no-videolut.ti3")
    let before = work.appending(path: "before.icc")
    try VideoSignalFreeProfile.writeNoVideoLUTCopy(of: ti3, to: noVideoLUT)
    try await run("colprof", ["-qh", arguments[6], "-D", "LumaProfile smoke", "-Y", "c:\(calibration.path)", "-O", before.path, noVideoLUT.deletingPathExtension().path])
    guard !ICCProfileEditor.hasTag("vcgt", in: try Data(contentsOf: before)) else {
        print("FAIL: colprof wrote a vcgt despite the no-VideoLUT calibration")
        print(try String(contentsOf: noVideoLUT, encoding: .utf8).components(separatedBy: "\nCAL").last!.prefix(600))
        setenv("PIPELINE_VERBOSE", "1", 1)
        try? await run("colprof", ["-v", "-qh", arguments[6], "-O", work.appending(path: "again.icc").path, noVideoLUT.deletingPathExtension().path])
        exit(1)
    }
    try await VideoSignalFreeProfile.finish(colprofOutput: before, calibrationURL: calibration, outputURL: output, workingDirectory: work, run: run)
    let description = try ICCProfileEditor.tagData("desc", in: try Data(contentsOf: output))!
    guard description == (try ICCProfileEditor.tagData("desc", in: try Data(contentsOf: before)))! else {
        print("FAIL: description changed"); exit(1)
    }
case "migrate":
    let input = try Data(contentsOf: URL(fileURLWithPath: arguments[3]))
    guard let converted = try await VideoSignalFreeProfile.converted(input, workingDirectory: work, run: run) else {
        print("FAIL: nothing to convert"); exit(1)
    }
    try converted.write(to: URL(fileURLWithPath: arguments[4]))
    // A converted profile converts to nothing.
    guard try await VideoSignalFreeProfile.converted(converted, workingDirectory: work, run: run) == nil else {
        print("FAIL: converted profile still converts"); exit(1)
    }
default:
    exit(2)
}

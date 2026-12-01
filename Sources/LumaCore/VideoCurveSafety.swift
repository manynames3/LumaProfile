import Foundation

/// The hard gate for a profile's `vcgt` (video card gamma) curve: the curve
/// macOS loads into a display's signal whenever the profile is set and when
/// the display wakes. A calibration curve that passes this check cannot make
/// a screen dark; LumaProfile refuses to install, and quarantines, any
/// profile whose curve fails it.
public enum VideoCurveSafety {
    public enum Verdict: Equatable, Sendable {
        /// No vcgt (nothing is loaded into the display) or a sane one.
        /// `warnings` are advice, not failures.
        case safe(warnings: [String])
        case unsafe(String)

        public var isSafe: Bool {
            if case .safe = self { return true }
            return false
        }
    }

    /// The curve's last value must be at least this: the brightest a
    /// calibrated white may be, relative to the panel's full white.
    public static let minimumWhite = 0.70
    /// Below this, white is being pulled down a lot in the signal; it is
    /// better to bring white closer with the monitor's own RGB controls.
    public static let adviseMonitorAdjustmentBelow = 0.90
    /// The curve at 50% input must stay at least this bright.
    public static let minimumMidpoint = 0.20
    /// The curve must start near black.
    public static let maximumBlack = 0.10
    /// Allowed step backwards between neighbouring samples (rounding only).
    static let monotonicTolerance = 0.002

    public static func validate(_ profile: Data) -> Verdict {
        if profile.range(of: Data("Dispwin Temp".utf8)) != nil {
            return .unsafe("it is an ArgyllCMS \"Dispwin Temp\" copy, not a finished profile")
        }
        // Not an ICC tag table LumaProfile can read: there is no vcgt to load
        // that it could judge (ColorSync validates the file itself).
        guard (try? ICCProfileEditor.tags(in: profile)) != nil else { return .safe(warnings: []) }
        let curves: [[Double]]?
        do {
            curves = try ICCProfileEditor.videoCardCurves(in: profile)
        } catch {
            return .unsafe("its video-card curve (vcgt) cannot be read: \(error)")
        }
        guard let curves else { return .safe(warnings: []) }
        return validate(curves: curves)
    }

    /// Checks red, green and blue curves sampled evenly from input 0 to 1.
    public static func validate(curves: [[Double]]) -> Verdict {
        let names = ["red", "green", "blue"]
        guard curves.count == 3, curves.allSatisfy({ $0.count >= 2 }) else {
            return .unsafe("its video-card curve (vcgt) does not have three usable channels")
        }
        var warnings: [String] = []
        for (index, curve) in curves.enumerated() {
            let name = names[index]
            guard curve.allSatisfy({ $0.isFinite }) else {
                return .unsafe("the \(name) curve has invalid values")
            }
            for position in 1..<curve.count where curve[position] < curve[position - 1] - monotonicTolerance {
                return .unsafe("the \(name) curve gets darker as the input gets brighter")
            }
            let first = curve[0]
            let last = curve[curve.count - 1]
            let middle = sample(curve, at: 0.5)
            if first > maximumBlack {
                return .unsafe(String(format: "the %@ curve starts at %.2f instead of near black", name, first))
            }
            if last < minimumWhite {
                return .unsafe(String(format: "the %@ curve ends at %.2f, which would make the screen too dark", name, last))
            }
            if middle < minimumMidpoint {
                return .unsafe(String(format: "the %@ curve is at %.2f halfway up, which would make the screen too dark", name, middle))
            }
            if last < adviseMonitorAdjustmentBelow {
                warnings.append(String(format: "The %@ channel is reduced to %.0f%% to reach the target white. For the smoothest result, bring white closer with the monitor's own RGB or colour-temperature controls and calibrate again.", name, last * 100))
            }
        }
        return .safe(warnings: warnings)
    }

    /// Whether a display's loaded curve is dark: every channel ends below
    /// `minimumWhite / 2`. Used to read back a display after switching its
    /// profile; macOS's own fade at display sleep must not reach this check.
    public static func isDark(endValues: [Double]) -> Bool {
        !endValues.isEmpty && endValues.allSatisfy { $0 < minimumWhite / 2 }
    }

    private static func sample(_ curve: [Double], at input: Double) -> Double {
        let position = input * Double(curve.count - 1)
        let lower = Int(position.rounded(.down))
        let upper = min(lower + 1, curve.count - 1)
        let fraction = position - Double(lower)
        return curve[lower] * (1 - fraction) + curve[upper] * fraction
    }
}

import Foundation

/// What the plotter's own answers to `$I` and `$$` say about where it lets the head go.
///
/// Which machine positions GRBL allows depends on how the firmware was built, and only
/// the plotter can say that. The app reads both at every connection and goes by them.
public struct FirmwareReport: Equatable, Sendable {
    /// The version from the `[VER:…]` line, or nil when `$I` had none.
    public var version: String?
    /// The option letters from the `[OPT:…]` line, or nil when `$I` had none.
    public var options: String?
    /// Whether the homed corner is machine zero. Nil until the plotter has shown it.
    public var homingForcesOrigin: Bool?
    /// Allowed machine positions on X and Y, when known.
    public var envelope: PlotBounds?
    /// Allowed machine positions on the pen axis, when known.
    public var rangeZ: ClosedRange<Double>?
    public var softLimitsEnabled: Bool

    /// `buildInfo` is the plotter's answer to `$I`; `profile` holds what `$$` reported.
    public init(buildInfo: String?, profile: MachineProfile) {
        let text = buildInfo ?? ""
        version = Self.version(inBuildInfo: text)
        options = GRBLProbeResult.options(inBuildInfo: text)
        // Build options, when listed, are the plotter's word. Otherwise go by what a
        // homing cycle showed.
        var profile = profile
        if let listed = GRBLProbeResult(buildInfo: text).homingForcesOrigin {
            profile.homingForcesOrigin = listed
        }
        homingForcesOrigin = profile.homingForcesOrigin
        envelope = profile.travelEnvelope
        rangeZ = profile.travelRangeZ
        softLimitsEnabled = profile.softLimitsEnabled
    }

    static func version(inBuildInfo text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("[VER:") else { continue }
            let body = trimmed.dropFirst(5).prefix { $0 != "]" }
            let version = body.split(separator: ":", omittingEmptySubsequences: false).first.map(String.init) ?? ""
            return version.isEmpty ? nil : version
        }
        return nil
    }

    /// Where machine zero is, in a sentence.
    public var machineZero: String {
        switch homingForcesOrigin {
        case true?:
            return "Home is machine zero (build option Z): an axis that homes to its low end counts up from 0."
        case false?:
            return "Standard build: machine zero is the high end of every axis, so positions run from minus the travel up to 0."
        case nil:
            return "The firmware has not shown where its machine zero is. The first Home shows it."
        }
    }

    /// The machine positions the soft limits allow, or nil when not known yet.
    public var allowedPositions: String? {
        guard let envelope, let rangeZ else { return nil }
        return String(
            format: "X %.0f to %.0f, Y %.0f to %.0f, Z %.0f to %.0f mm",
            envelope.minX, envelope.maxX, envelope.minY, envelope.maxY, rangeZ.lowerBound, rangeZ.upperBound
        )
    }

    /// One line for the console and the calibration summary.
    public var summary: String {
        var parts: [String] = []
        if let version {
            parts.append("GRBL \(version)" + (options.map { ", options \($0.isEmpty ? "none" : $0)" } ?? ""))
        } else {
            parts.append("The firmware did not answer $I")
        }
        parts.append(machineZero)
        if let allowedPositions {
            parts.append("Soft limits ($20) are \(softLimitsEnabled ? "on" : "off"); they cover \(allowedPositions) in machine positions.")
        } else {
            parts.append("Soft limits ($20) are \(softLimitsEnabled ? "on" : "off").")
        }
        return parts.joined(separator: ". ").replacingOccurrences(of: ".. ", with: ". ")
    }
}

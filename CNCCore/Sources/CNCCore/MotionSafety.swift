import Foundation

/// Host-side travel envelope checks (machine coordinates), independent of GRBL `$20`.
public enum MotionSafety {
    /// G54/work offset: machine = work + offset.
    public static func workOffset(
        machinePosition mpos: SIMD3<Double>,
        workPosition wpos: SIMD3<Double>
    ) -> (x: Double, y: Double) {
        (mpos.x - wpos.x, mpos.y - wpos.y)
    }

    /// Prefer explicit WCO from the status report when available.
    public static func workOffset(from status: GRBLStatus) -> (x: Double, y: Double)? {
        guard status.hasReliableWorkOffset else { return nil }
        if status.sawWCO {
            return (status.wco.x, status.wco.y)
        }
        return workOffset(machinePosition: status.mpos, workPosition: status.wpos)
    }

    public static func machineBounds(
        workBounds: PlotBounds,
        offsetX: Double,
        offsetY: Double
    ) -> PlotBounds {
        PlotBounds(
            minX: workBounds.minX + offsetX,
            minY: workBounds.minY + offsetY,
            maxX: workBounds.maxX + offsetX,
            maxY: workBounds.maxY + offsetY
        )
    }

    /// The machine positions GRBL lets X and Y reach, by its own soft-limit rule.
    ///
    /// A stock build keeps every axis between minus its travel and zero, whichever end
    /// it homes to. A build that makes the homed corner machine zero
    /// (`HOMING_FORCE_SET_ORIGIN`) runs an axis from zero up to its travel when that
    /// axis homes to its low end (its `$23` bit set), and from minus travel to zero
    /// otherwise. Nil when an axis homes to its low end and the build is not known.
    public static func travelEnvelope(
        travelX: Double,
        travelY: Double,
        homingDirInvertMask: Int,
        homingForcesOrigin: Bool?
    ) -> PlotBounds? {
        guard let x = axisRange(travel: travelX, homesLow: homingDirInvertMask & 1 != 0, forcesOrigin: homingForcesOrigin),
              let y = axisRange(travel: travelY, homesLow: homingDirInvertMask & 2 != 0, forcesOrigin: homingForcesOrigin)
        else { return nil }
        return PlotBounds(minX: x.lowerBound, minY: y.lowerBound, maxX: x.upperBound, maxY: y.upperBound)
    }

    /// One axis of `travelEnvelope`.
    public static func axisRange(travel: Double, homesLow: Bool, forcesOrigin: Bool?) -> ClosedRange<Double>? {
        let travel = max(0, travel)
        guard homesLow else { return -travel...0 }
        guard let forcesOrigin else { return nil }
        return forcesOrigin ? 0...travel : -travel...0
    }

    /// Whether the firmware makes the homed corner machine zero, judged from the machine
    /// position reported right after a homing cycle.
    ///
    /// A stock build leaves the head at minus the pull-off distance, or at minus travel
    /// plus pull-off, so anything but zero on X or Y means a stock build.
    public static func homingForcesOrigin(homedMachinePosition mpos: SIMD3<Double>) -> Bool {
        abs(mpos.x) < 0.005 && abs(mpos.y) < 0.005
    }

    /// The same, for firmware that leaves the head a pull-off away from zero.
    ///
    /// Grbl_ESP32 puts home at its home position (0 unless changed) plus the pull-off when
    /// an axis homes to its low end, and lets that axis run up to its travel, as a build
    /// with `HOMING_FORCE_SET_ORIGIN` does. A stock GRBL build leaves such an axis near
    /// minus its travel. So an axis that homes low and ends nearer zero than minus half its
    /// travel counts up from home. An axis that homes high runs from minus its travel to
    /// zero either way, and says nothing.
    public static func homingForcesOrigin(homedMachinePosition mpos: SIMD3<Double>, profile: MachineProfile) -> Bool {
        if homingForcesOrigin(homedMachinePosition: mpos) { return true }
        let homedLow = [
            (position: mpos.x, travel: profile.travelX, low: profile.homingDirInvertX),
            (position: mpos.y, travel: profile.travelY, low: profile.homingDirInvertY),
        ].filter(\.low)
        guard !homedLow.isEmpty else { return false }
        return homedLow.allSatisfy { $0.position > -$0.travel / 2 }
    }

    public static func fits(_ bounds: PlotBounds, envelope: PlotBounds, margin: Double = 0.05) -> Bool {
        bounds.minX >= envelope.minX - margin
            && bounds.minY >= envelope.minY - margin
            && bounds.maxX <= envelope.maxX + margin
            && bounds.maxY <= envelope.maxY + margin
    }
}

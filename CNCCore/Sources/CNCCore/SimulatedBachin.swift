import Foundation

/// The address of the plotter that is no plotter: `LinkTransport` opens its simulated
/// plotter for it, where a serial port path or a network address opens a real one.
public enum SimulatedLink {
    public static let scheme = "sim://"
    public static let path = scheme + "bachin-3c-ta4"
    /// As the workspace names it.
    public static let label = "Simulated Bachin 3C TA4"
    /// The speeds the simulated plotter can be run at, times real time.
    public static let speeds: [Double] = [1, 4, 16]

    public static func isSimulated(_ path: String) -> Bool {
        path.lowercased().hasPrefix(scheme)
    }
}

extension SimulatedPlotter {
    /// A simulated Bachin 3C TA4, set up as a commissioned one is: its short rail is X
    /// (199 mm) and its long rail Y (298 mm), it homes both to the corner that is machine
    /// zero, soft limits are on, and the pen is up at the height it was switched on at,
    /// 5 mm above the lowest it draws at. A pen is in the clamp, seated at the height
    /// Penlift seats one (`MachineProfile.penSeatZ`).
    ///
    /// Its moves take real time and its sheet records ink (`Timing.realistic`).
    ///
    /// It speaks GRBL 1.1h, not the real plotter's Grbl_ESP32, and it has no
    /// acceleration: a move takes exactly its length over its speed.
    public static func bachin3CTA4() -> SimulatedPlotter {
        let plotter = SimulatedPlotter()
        plotter.timing = .realistic
        plotter.homingForcesOrigin = true
        plotter.plannerBlocks = 16
        let settings: [(String, Double)] = [
            ("$3", 6), ("$10", 1), ("$20", 1), ("$21", 0), ("$22", 1), ("$23", 3),
            ("$24", 100), ("$25", 2000), ("$27", 1),
            ("$100", 100), ("$101", 100), ("$102", 100),
            ("$110", 5000), ("$111", 5000), ("$112", 5000),
            ("$120", 2500), ("$121", 2500), ("$122", 4000),
            ("$130", 199), ("$131", 298), ("$132", 300),
        ]
        for (name, value) in settings { plotter.set(name, value) }
        let profile = MachineProfile.simulatedBachin3CTA4
        plotter.setWorkOffset(SIMD3(0, 0, profile.penWorkOffsetZ ?? 0))
        plotter.paperZ = profile.penSeatZ + (profile.penWorkOffsetZ ?? 0)
        return plotter
    }
}

extension MachineProfile {
    /// Penlift's setup for the simulated plotter, in bed axes: what commissioning a real
    /// Bachin 3C TA4 leaves. It is never saved over the setup of a real plotter.
    public static var simulatedBachin3CTA4: MachineProfile {
        var profile = MachineProfile()
        profile.name = "Simulated plotter"
        profile.travelX = 298
        profile.travelY = 199
        profile.travelZ = 300
        profile.invertX = true
        profile.invertY = false
        profile.invertZ = true
        profile.stepsPerMmX = 100
        profile.stepsPerMmY = 100
        profile.stepsPerMmZ = 100
        profile.softLimitsEnabled = true
        profile.hardLimitsEnabled = false
        profile.homingEnabled = true
        profile.homingDirInvertMask = 3
        profile.homingForcesOrigin = true
        profile.softLimitsBlockPenLift = false
        profile.axesSwapped = true
        profile.penUpAtPowerOn = true
        profile.penUpZ = 5
        profile.penDownZ = 0
        profile.commissioningComplete = true
        profile.clampPressureRange()
        return profile
    }
}

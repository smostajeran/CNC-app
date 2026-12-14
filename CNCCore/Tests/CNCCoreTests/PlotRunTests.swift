import XCTest
@testable import CNCCore

final class PlotRunTests: XCTestCase {
    func testClockRunsOnlyWhileTheRunIsMoving() {
        var run = PlotRun(kind: .plot, estimatedTotal: 600, now: 100)
        run.tick(now: 130)
        XCTAssertEqual(run.elapsed, 30, accuracy: 0.001)

        run.streamerReported(.paused, progress: 0.25, now: 140)
        XCTAssertEqual(run.phase, .holding(confirmed: false))
        run.tick(now: 400)
        XCTAssertEqual(run.elapsed, 40, accuracy: 0.001, "a held plot does not accumulate time")

        run.streamerReported(.running, progress: 0.25, now: 500)
        run.tick(now: 510)
        XCTAssertEqual(run.elapsed, 50, accuracy: 0.001)
    }

    func testHoldIsOnlyConfirmedByTheController() {
        var run = PlotRun(kind: .plot, now: 0)
        run.streamerReported(.paused, progress: 0.4, now: 1)
        XCTAssertEqual(run.phase, .holding(confirmed: false))
        run.controllerReported(state: "Run")
        XCTAssertEqual(run.phase, .holding(confirmed: false))
        XCTAssertFalse(run.canResume)
        run.controllerReported(state: "Hold:1")
        XCTAssertEqual(run.phase, .holding(confirmed: false))
        XCTAssertFalse(run.canResume)
        run.controllerReported(state: "Hold:0")
        XCTAssertEqual(run.phase, .holding(confirmed: true))
        XCTAssertTrue(run.canResume)
        XCTAssertFalse(run.canHold)
    }

    func testStopIsNotStoppedUntilItIsAcknowledged() {
        var run = PlotRun(kind: .plot, now: 0)
        run.streamerReported(.running, progress: 0.62, now: 10)
        run.stopRequested(now: 11)
        XCTAssertEqual(run.phase, .stopping)
        XCTAssertTrue(run.isActive)
        XCTAssertFalse(run.canResume)

        // The streamer's own state changes must not decide the outcome.
        run.streamerReported(.cancelled, progress: 0.62, now: 12)
        run.streamerReported(.fault("ALARM:3"), progress: 0.62, now: 12)
        run.streamerReported(.completed, progress: 1, now: 12)
        XCTAssertEqual(run.phase, .stopping)

        run.stopResolved(.unconfirmed, now: 18)
        XCTAssertEqual(run.phase, .stopUnconfirmed)
        XCTAssertTrue(run.isActive, "an unconfirmed stop still owns the machine")
        XCTAssertFalse(run.canResume)
        XCTAssertTrue(run.canRequestStop, "the stop can be retried")

        run.stopRequested(now: 19)
        run.stopResolved(.acknowledged(alarm: false), now: 20)
        XCTAssertEqual(run.phase, .stopped(alarm: false))
        XCTAssertFalse(run.isActive)
        XCTAssertEqual(run.progress, 0.62, accuracy: 0.0001)
    }

    func testLostLinkFreezesProgressAndCannotResume() {
        var run = PlotRun(kind: .plot, now: 0)
        run.streamerReported(.running, progress: 0.47, now: 30)
        run.linkLost(portOpen: true, now: 34)
        XCTAssertEqual(run.phase, .connectionLost(portOpen: true))
        XCTAssertFalse(run.canResume)
        XCTAssertFalse(run.canHold)
        XCTAssertFalse(run.canRequestStop)
        XCTAssertNil(run.remaining)

        // Late streamer noise must not revive the run or move its numbers.
        run.streamerReported(.running, progress: 0.9, now: 35)
        run.streamerReported(.completed, progress: 1, now: 36)
        run.tick(now: 500)
        XCTAssertEqual(run.phase, .connectionLost(portOpen: true))
        XCTAssertEqual(run.progress, 0.47, accuracy: 0.0001)
        XCTAssertEqual(run.elapsed, 34, accuracy: 0.001)

        run.linkLost(portOpen: false, now: 40)
        XCTAssertEqual(run.phase, .connectionLost(portOpen: false))
    }

    func testFailedWriteCountsAsALostLink() {
        var run = PlotRun(kind: .plot, now: 0)
        run.streamerReported(.fault("error:send_failed"), progress: 0.2, now: 5)
        XCTAssertEqual(run.phase, .connectionLost(portOpen: true))

        var other = PlotRun(kind: .plot, now: 0)
        other.streamerReported(.fault("error:20"), progress: 0.2, now: 5)
        XCTAssertEqual(other.phase, .faulted("error:20"))
    }

    func testEmergencyStopEndsTheRunWithoutClaimingAnAcknowledgedStop() {
        var run = PlotRun(kind: .plot, now: 0)
        run.streamerReported(.running, progress: 0.3, now: 5)
        run.emergencyStopped(now: 6)
        XCTAssertEqual(run.phase, .emergencyStopped)
        run.streamerReported(.cancelled, progress: 0.3, now: 7)
        run.stopResolved(.acknowledged(alarm: true), now: 8)
        XCTAssertEqual(run.phase, .emergencyStopped)
        XCTAssertFalse(run.canResume)
    }

    func testCompletionAndRemainingEstimate() {
        var run = PlotRun(kind: .plot, estimatedTotal: 200, now: 0)
        XCTAssertEqual(run.remaining ?? -1, 200, accuracy: 0.001)
        run.streamerReported(.running, progress: 0.5, now: 50)
        run.tick(now: 50)
        XCTAssertEqual(run.remaining ?? -1, 50, accuracy: 0.001, "measured pace replaces the estimate")
        run.streamerReported(.completed, progress: 1, now: 100)
        XCTAssertEqual(run.phase, .completed)
        XCTAssertEqual(run.progress, 1)
        XCTAssertFalse(run.isActive)
    }

    func testPenChangeWaitCanContinue() {
        var run = PlotRun(kind: .plot, now: 0)
        run.streamerReported(.waitingForPenChange, progress: 0.5, now: 10)
        XCTAssertEqual(run.phase, .waitingForPenChange)
        XCTAssertTrue(run.canResume)
        run.streamerReported(.running, progress: 0.5, now: 20)
        XCTAssertEqual(run.phase, .running)
    }
}

final class FrameGateTests: XCTestCase {
    func testStartNeedsAFramePassForExactlyThisJob() {
        var gate = FrameGate()
        XCTAssertFalse(gate.isSatisfied(for: "job-a"))
        gate.framePassCompleted(for: "job-a")
        XCTAssertTrue(gate.isSatisfied(for: "job-a"))
        XCTAssertFalse(gate.isSatisfied(for: "job-a-moved"), "moving the artwork invalidates the frame")
        gate.invalidate()
        XCTAssertFalse(gate.isSatisfied(for: "job-a"))
    }
}

final class LinkWatchdogTests: XCTestCase {
    func testExpiresOnlyWhileArmedAndSilent() {
        var watchdog = LinkWatchdog(timeout: 4)
        XCTAssertFalse(watchdog.hasExpired(now: 100), "idle plotter is never reported lost")
        watchdog.arm(now: 0)
        watchdog.heardFromController(now: 3)
        XCTAssertFalse(watchdog.hasExpired(now: 6.9))
        XCTAssertTrue(watchdog.hasExpired(now: 7.1))
        watchdog.disarm()
        watchdog.heardFromController(now: 8)
        XCTAssertFalse(watchdog.hasExpired(now: 100))
    }
}

final class ArtworkPlacementTests: XCTestCase {
    private func page(with element: (UUID) -> PageElement) -> PageDocument {
        var page = PageDocument(format: .a4OnTA4Bed, bedOriginX: 20, bedOriginY: 0)
        page.elements = [element(page.defaultLayerID)]
        return page
    }

    private func rect(_ layer: UUID, x: Double, y: Double, w: Double = 100, h: Double = 60) -> PageElement {
        PageElement(name: "R", kind: .shape(.rect), xMm: x, yMm: y, widthMm: w, heightMm: h, layerID: layer)
    }

    func testDrawBoundsIgnoreTravelAndTheParkMove() {
        let job = PlotJob(commands: [
            .move(PlotPoint(x: 80, y: 14)),
            .line(PlotPoint(x: 180, y: 14)),
            .line(PlotPoint(x: 180, y: 74)),
            .move(PlotPoint(x: 0, y: 0)),
        ])
        let bounds = try! XCTUnwrap(job.drawBounds)
        XCTAssertEqual(bounds.minX, 80)
        XCTAssertEqual(bounds.minY, 14)
        XCTAssertEqual(bounds.maxX, 180)
        XCTAssertEqual(bounds.maxY, 74)
        XCTAssertEqual(job.bounds.minX, 0, "the full bounds still include the park move")
        XCTAssertNil(PlotJob(commands: [.move(PlotPoint(x: 1, y: 1))]).drawBounds)
    }

    func testFitReportsWhichEdgeIsCrossed() {
        let fitting = page { self.rect($0, x: 60, y: 14) }
        let placed = try! XCTUnwrap(ArtworkPlacement.placedJob(page: fitting, profile: .ta4))
        XCTAssertEqual(ArtworkPlacement.fit(drawBounds: placed.drawBounds, page: fitting, profile: .ta4), .fits)

        let overRight = page { self.rect($0, x: 230, y: 14) }
        let overflow = try! XCTUnwrap(ArtworkPlacement.placedJob(page: overRight, profile: .ta4))
        let fit = ArtworkPlacement.fit(drawBounds: overflow.drawBounds, page: overRight, profile: .ta4)
        XCTAssertEqual(fit, .outsideSheet([.right]))
        XCTAssertFalse(fit.allowsFraming)
        XCTAssertThrowsError(try PageComposer.compose(overRight, profile: .ta4), "the composer refuses the same page")

        XCTAssertEqual(ArtworkPlacement.fit(drawBounds: nil, page: fitting, profile: .ta4), .noArtwork)
        XCTAssertFalse(ArtworkFit.noArtwork.allowsFraming)
    }

    func testSheetHangingOffTheBedIsReportedSeparately() {
        var page = page { self.rect($0, x: 10, y: 10) }
        page.bedOriginX = 150
        let placed = ArtworkPlacement.placedJob(page: page, profile: .ta4)
        XCTAssertEqual(
            ArtworkPlacement.fit(drawBounds: placed?.drawBounds, page: page, profile: .ta4),
            .sheetOutsideBed
        )
    }

    func testPlacementIsMeasuredFromThePaperOriginNotTheBed() {
        var page = page { self.rect($0, x: 60, y: 14) }
        let element = page.elements[0]
        let onSheet = try! XCTUnwrap(ArtworkPlacement.boundsOnSheet(of: element, profile: .ta4))
        XCTAssertEqual(onSheet.minX, 60, accuracy: 0.001)
        XCTAssertEqual(onSheet.minY, 14, accuracy: 0.001)

        // Moving the paper on the bed moves the plot, but not the placement on the sheet.
        page.bedOriginX = 45
        page.bedOriginY = 5
        let moved = try! XCTUnwrap(ArtworkPlacement.boundsOnSheet(of: page.elements[0], profile: .ta4))
        XCTAssertEqual(moved.minX, 60, accuracy: 0.001)
        let onBed = try! XCTUnwrap(ArtworkPlacement.placedJob(page: page, profile: .ta4)?.drawBounds)
        XCTAssertEqual(onBed.minX, 105, accuracy: 0.001)
        XCTAssertEqual(onBed.minY, 19, accuracy: 0.001)

        // Moving the artwork leaves the paper origin alone.
        let nudged = ArtworkPlacement.moving(element, lowerLeftTo: 30, 20, profile: .ta4)
        let nudgedBounds = try! XCTUnwrap(ArtworkPlacement.boundsOnSheet(of: nudged, profile: .ta4))
        XCTAssertEqual(nudgedBounds.minX, 30, accuracy: 0.001)
        XCTAssertEqual(nudgedBounds.minY, 20, accuracy: 0.001)
        XCTAssertEqual(page.bedOriginX, 45)
    }

    func testCenterAndFitKeepTheDrawingOnTheSheet() {
        let source = page { self.rect($0, x: 230, y: 150) }
        let element = source.elements[0]

        let centered = ArtworkPlacement.centered(element, on: source.format, profile: .ta4)
        let c = try! XCTUnwrap(ArtworkPlacement.boundsOnSheet(of: centered, profile: .ta4))
        XCTAssertEqual(c.minX, (297 - 100) / 2, accuracy: 0.001)
        XCTAssertEqual(c.minY, (200 - 60) / 2, accuracy: 0.001)

        var rotated = element
        rotated.rotationDegrees = 90
        let fitted = ArtworkPlacement.fitted(rotated, to: source.format, marginMm: 5, profile: .ta4)
        let f = try! XCTUnwrap(ArtworkPlacement.boundsOnSheet(of: fitted, profile: .ta4))
        XCTAssertGreaterThanOrEqual(f.minX, 5 - 0.001)
        XCTAssertGreaterThanOrEqual(f.minY, 5 - 0.001)
        XCTAssertLessThanOrEqual(f.maxX, 292 + 0.001)
        XCTAssertLessThanOrEqual(f.maxY, 195 + 0.001)
        XCTAssertEqual(f.height, 190, accuracy: 0.01, "the limiting side fills the sheet inside the margin")

        var fittedPage = source
        fittedPage.elements = [fitted]
        XCTAssertNoThrow(try PageComposer.compose(fittedPage, profile: .ta4))
    }

    func testSplitFollowsAcknowledgedLines() {
        let gcode = """
        G21
        G90
        G0 Z5
        G0 X10 Y10
        G1 Z0 F500
        G1 X20 Y10 F1500
        G1 X20 Y20
        G1 X10 Y20
        G0 Z5
        G0 X0 Y0
        """
        let parsed = GCodeParser.parse(gcode, defaultFeed: 1500, defaultRapid: 3000)
        XCTAssertEqual(parsed.commandLineIndices.count, parsed.plotJob.commands.count)
        XCTAssertEqual(parsed.plottedFraction(ackedLines: 0), 0)
        XCTAssertEqual(parsed.plottedFraction(ackedLines: 3), 0, "setup lines draw nothing")
        XCTAssertEqual(parsed.plottedFraction(ackedLines: 10), 1)
        let mid = parsed.plottedFraction(ackedLines: 6)
        XCTAssertGreaterThan(mid, 0)
        XCTAssertLessThan(mid, 1)

        let (done, rest) = parsed.plotJob.split(atFraction: mid)
        XCTAssertEqual(done.commands.count + rest.commands.count, parsed.plotJob.commands.count + 1)
        if case .move(let p)? = rest.commands.first {
            XCTAssertEqual(p.x, 20, accuracy: 0.001, "the remainder starts where the plotted part ended")
        } else {
            XCTFail("remainder should start with a move")
        }
        XCTAssertTrue(parsed.plotJob.split(atFraction: 0).done.commands.isEmpty)
        XCTAssertTrue(parsed.plotJob.split(atFraction: 1).remaining.commands.isEmpty)
    }
}

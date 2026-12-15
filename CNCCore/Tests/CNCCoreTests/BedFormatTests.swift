import XCTest
@testable import CNCCore

/// The pages Compose offers follow the bed. The Bachin 3C TA4 reaches 298 × 199 mm, 1 mm
/// short of the stock TA-4's A4 page (297 × 200).
final class BedFormatTests: XCTestCase {
    private let bed3C = MachineProfile(travelX: 298, travelY: 199)

    func testTheStockBedKeepsItsList() {
        XCTAssertEqual(PageFormat.presets(for: .ta4), PageFormat.presets.filter { $0.fits(on: .ta4) })
        XCTAssertEqual(PageFormat.bedSafeA4(on: .ta4), .a4OnTA4Bed)
    }

    func testTheTA4BedGetsAnA4PageAndAFullBedPageThatFit() throws {
        let formats = PageFormat.presets(for: bed3C)
        XCTAssertTrue(formats.allSatisfy { $0.fits(on: bed3C) }, "\(formats)")

        let a4 = try XCTUnwrap(formats.first)
        XCTAssertEqual(a4, PageFormat.bedSafeA4(on: bed3C))
        XCTAssertEqual(a4.name, "A4 landscape")
        XCTAssertEqual(a4.widthMm, 297)
        XCTAssertEqual(a4.heightMm, 199)
        XCTAssertNotEqual(a4.id, PageFormat.a4OnTA4Bed.id, "a different size needs its own id")

        let full = try XCTUnwrap(formats.first { $0.name == "Full bed" })
        XCTAssertEqual(full.widthMm, 298)
        XCTAssertEqual(full.heightMm, 199)
        XCTAssertEqual(Set(formats.map(\.id)).count, formats.count, "ids stay unique")
    }

    func testABedTooSmallForA4OffersNone() {
        XCTAssertNil(PageFormat.bedSafeA4(on: MachineProfile(travelX: 250, travelY: 199)))
        XCTAssertNil(PageFormat.bedSafeA4(on: MachineProfile(travelX: 298, travelY: 150)))
    }
}

import XCTest
@testable import CNCCore

final class DesignTemplateTests: XCTestCase {
    func testEveryTemplateComposesOnTheTA4WithoutWarnings() throws {
        XCTAssertGreaterThanOrEqual(DesignTemplates.all.count, 10)
        XCTAssertEqual(Set(DesignTemplates.all.map(\.id)).count, DesignTemplates.all.count)
        for template in DesignTemplates.all {
            let page = template.applied(to: PageDocument(bedOriginX: 0, bedOriginY: 0), profile: .ta4)
            XCTAssertEqual(page.format, template.format, template.id)
            XCTAssertFalse(page.elements.isEmpty, template.id)
            let composed = try PageComposer.compose(page, profile: .ta4)
            XCTAssertFalse(composed.hasBlockingOverflow, "\(template.id): \(composed.warnings)")
            XCTAssertTrue(composed.warnings.isEmpty, "\(template.id): \(composed.warnings)")
            XCTAssertGreaterThan(composed.job.commands.count, 100, template.id)

            // Everything drawn stays on the sheet, clear of its edge. The sheet is at the
            // bed's corner here, so bed coordinates are paper coordinates.
            let drawn = try XCTUnwrap(ArtworkPlacement.placedJob(page: page, profile: .ta4)?.drawBounds, template.id)
            XCTAssertGreaterThanOrEqual(drawn.minX, 2, template.id)
            XCTAssertGreaterThanOrEqual(drawn.minY, 2, template.id)
            XCTAssertLessThanOrEqual(drawn.maxX, template.format.widthMm - 2, template.id)
            XCTAssertLessThanOrEqual(drawn.maxY, template.format.heightMm - 2, template.id)
        }
    }

    func testApplyingATemplateKeepsLayersAndThePaperOriginWhereItFits() throws {
        var page = PageDocument(format: .placeCard, bedOriginX: 250, bedOriginY: 120)
        page.layers[0].name = "My pen"
        let template = try XCTUnwrap(DesignTemplates.template(id: "sign"))
        let applied = template.applied(to: page, profile: .ta4)
        XCTAssertEqual(applied.layers, page.layers)
        XCTAssertTrue(applied.elements.allSatisfy { $0.layerID == page.defaultLayerID })
        // A 297 × 200 sheet no longer fits the 390 × 200 bed from X 250 Y 120.
        XCTAssertEqual(applied.bedOriginX, 93, accuracy: 0.001)
        XCTAssertEqual(applied.bedOriginY, 0, accuracy: 0.001)

        let card = try XCTUnwrap(DesignTemplates.template(id: "gift-tag"))
        let kept = card.applied(to: page, profile: .ta4)
        XCTAssertEqual(kept.bedOriginX, 250)
        XCTAssertEqual(kept.bedOriginY, 120)
    }

    func testTemplateTextUsesKnownFontsAndPlainCharacters() {
        for template in DesignTemplates.all {
            for element in template.elements(layerID: UUID()) {
                guard case .textBox(let text, let style) = element.kind else { continue }
                let font = StrokeFontLibrary.font(named: style.fontName)
                XCTAssertNotNil(font, "\(template.id): \(style.fontName)")
                XCTAssertTrue(
                    TextLayoutEngine.missingGlyphs(in: text, font: font ?? StrokeFontLibrary.penliftStick).isEmpty,
                    "\(template.id): \(text)"
                )
            }
        }
    }
}

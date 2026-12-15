import XCTest
@testable import CNCCore

final class GeneratePromptTests: XCTestCase {
    private let fine = GeneratePen(number: 1, name: "Fineliner", tipWidthMm: 0.3, colorName: "black")
    private let broad = GeneratePen(number: 2, name: "Marker", tipWidthMm: 0.7, colorName: "blue")

    private func request(pens: [GeneratePen]? = nil, style: GenerateStyle = .blueprint) -> GenerateRequest {
        GenerateRequest(
            idea: "  a vintage film camera  ",
            style: style,
            widthMm: 277,
            heightMm: 180,
            pens: pens ?? [fine, broad]
        )
    }

    func testUserPromptNamesTheDrawingAreaInMillimetres() {
        let text = GeneratePrompt.user(request())
        XCTAssertTrue(text.contains("277 × 180 mm"), text)
        XCTAssertTrue(text.contains(#"viewBox="0 0 277 180""#), text)
    }

    func testUserPromptRoundsAnAwkwardAreaToTenthsOfAMillimetre() {
        var awkward = request()
        awkward.widthMm = 199.96
        awkward.heightMm = 148.04
        let text = GeneratePrompt.user(awkward)
        XCTAssertTrue(text.contains(#"viewBox="0 0 200 148""#), text)
    }

    func testUserPromptListsEveryPenWithItsWidthColourAndGroup() {
        let text = GeneratePrompt.user(request())
        XCTAssertTrue(text.contains("pen-1: Fineliner, 0.3 mm, black"), text)
        XCTAssertTrue(text.contains("pen-2: Marker, 0.7 mm, blue"), text)
    }

    func testBroadestPenGetsTheOutlinesAndFinestGetsTheDetail() {
        let pens = [fine, broad]
        XCTAssertTrue(GeneratePrompt.role(of: broad, among: pens).contains("outlines"))
        XCTAssertTrue(GeneratePrompt.role(of: fine, among: pens).contains("hatching"))
    }

    func testAMiddlePenGetsSecondaryLines() {
        let middle = GeneratePen(number: 3, name: "Ballpoint", tipWidthMm: 0.5, colorName: "red")
        XCTAssertTrue(GeneratePrompt.role(of: middle, among: [fine, broad, middle]).contains("secondary"))
    }

    func testASinglePenDrawsEverything() {
        XCTAssertTrue(GeneratePrompt.role(of: fine, among: [fine]).contains("everything"))
    }

    func testPensOfOneWidthAreToldApartByColourNotByWeight() {
        let other = GeneratePen(number: 2, name: "Fineliner", tipWidthMm: 0.3, colorName: "red")
        XCTAssertTrue(GeneratePrompt.role(of: fine, among: [fine, other]).contains("main"))
        XCTAssertTrue(GeneratePrompt.role(of: other, among: [fine, other]).contains("accent"))
    }

    func testUserPromptCarriesTheStyleGuidanceAndTheTrimmedIdea() {
        let text = GeneratePrompt.user(request(style: .floorPlan))
        XCTAssertTrue(text.contains(GenerateStyle.floorPlan.guidance), text)
        XCTAssertTrue(text.hasSuffix("Draw: a vintage film camera"), text)
    }

    func testEveryStyleHasATitleAndGuidanceOfItsOwn() {
        XCTAssertEqual(GenerateStyle.allCases.map(\.title), ["Blueprint", "Patent drawing", "Floor plan", "Line art"])
        XCTAssertEqual(Set(GenerateStyle.allCases.map(\.guidance)).count, 4)
        XCTAssertTrue(GenerateStyle.blueprint.guidance.contains("title block"))
    }

    func testSystemPromptKeepsThePlanningShortEnoughToLeaveRoomForTheDrawing() {
        let text = GeneratePrompt.system
        XCTAssertTrue(text.contains("fixed allowance"), "the limit on the whole reply is not stated")
        XCTAssertTrue(text.contains("as you write"), "it is not told to work coordinates out while writing")
        XCTAssertTrue(text.contains("cut off"), "it is not told what running out costs")
    }

    func testSystemPromptSetsTheRulesTheParserDependsOn() {
        let text = GeneratePrompt.system
        for needle in [#"<g id="pen-1">"#, "viewBox", "no fill", "stroke-dasharray", "one complete SVG"] {
            XCTAssertTrue(text.contains(needle), "system prompt should mention \(needle)")
        }
    }

    func testRefineAsksForTheWholeDrawingAgainWithTheChange() {
        let text = GeneratePrompt.refine("  add dimension lines ")
        XCTAssertTrue(text.hasPrefix("Change the drawing: add dimension lines"), text)
        XCTAssertTrue(text.contains("complete"), text)
    }
}

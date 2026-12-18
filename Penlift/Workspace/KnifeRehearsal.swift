import CNCCore
import Foundation

/// Cutting with a knife, driven through the app the way the Pen settings panel does it:
/// the tool is switched, a material picked, the test cut added, and the job that would be
/// sent is read back. No plotter is involved.
@MainActor
enum KnifeRehearsal {
    /// A frame with a window in it.
    private static let frameSVG = """
    <svg xmlns="http://www.w3.org/2000/svg" width="100mm" height="80mm" viewBox="0 0 100 80">
      <rect x="10" y="10" width="80" height="60" fill="none" stroke="black"/>
      <rect x="40" y="30" width="20" height="20" fill="none" stroke="black"/>
    </svg>
    """

    static func run() -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }

        let model = AppModel(workStore: nil)
        model.requiresPenSeating = false
        model.machine = .ta4
        guard model.importArtwork(text: frameSVG, name: "Frame.svg", isSVG: true, url: nil),
              let layer = model.activePenLayer?.id else {
            return ["the frame did not load: \(model.lastError ?? "no pen layer")"]
        }
        func pen() -> PenPreset { model.page.layers.first { $0.id == layer }?.pen ?? .ballpoint }
        func cuts() -> [PathSegment] {
            model.composedPage.map { PathOptimizer.extractDrawPaths(from: $0.job) } ?? []
        }
        /// True for the frame (280 mm round), false for the window (80 mm) and the test cut.
        func isFrame(_ path: PathSegment) -> Bool { path.lengthMm > 200 }

        // As a pen, the two outlines are drawn once each.
        let drawn = cuts()
        check(drawn.count == 2, "the frame was drawn as \(drawn.count) strokes")
        let drawnLength = drawn.reduce(0) { $0 + $1.lengthMm }
        let drawnLines = model.composedPage?.gcode.components(separatedBy: "\n").filter { $0.hasPrefix("G1") }.count ?? 0

        // The tool picker: a knife, set up for its first material.
        model.updateLayer(layer) { $0.pen.useKnife(for: $0.pen.knife.material ?? .paper) }
        check(pen().tool == .knife && pen().knife.material == .paper, "picking the knife did not set it up")
        check(pen().name == "Knife" && pen().summary == "Knife for paper", "the knife is called “\(pen().summary)”")
        check(!pen().handwritingMotion && pen().strokeDirection == .any, "the knife kept a pen's handwriting or direction")
        var cut = cuts()
        check(cut.count == 2 && cut.first.map(isFrame) == false && cut.last.map(isFrame) == true,
              "the window was not cut before the frame round it")
        check(cut.reduce(0) { $0 + $1.lengthMm } > drawnLength + 2 * pen().knife.overcutMm,
              "the cuts were no longer than the drawn lines: no overcut or corner swings")
        let cutLines = model.composedPage?.gcode.components(separatedBy: "\n").filter { $0.hasPrefix("G1") }.count ?? 0
        check(cutLines > drawnLines, "the job sent for the knife has no extra moves at its corners")

        // The material picker: card is cut twice, each shape finished before the next.
        model.updateLayer(layer) { $0.pen.useKnife(for: .card) }
        check(pen().passes == KnifeMaterial.card.passes && pen().drawFeed == KnifeMaterial.card.cutFeed,
              "picking card did not set its passes and speed")
        cut = cuts()
        check(cut.map(isFrame) == [false, false, true, true], "card was not cut shape by shape, twice: \(cut.map(isFrame))")
        check(model.lastError == nil, "setting the knife up reported: \(model.lastError ?? "")")

        // A larger blade offset moves the holder further ahead; the sheet is still one job.
        model.updateLayer(layer) { $0.pen.knife.bladeOffsetMm = 0.5 }
        check(cuts().count == 4 && cuts() != cut, "changing the blade offset did not change the job")

        // The test cut goes on the page on the knife, and is cut like the rest.
        model.addKnifeTestCut()
        check(model.page.elements.count == 2 && model.page.elements.last?.layerID == layer,
              "the test cut was not added on the knife")
        cut = cuts()
        check(cut.count == 8, "with the test cut there were \(cut.count) cuts, not 8")
        check(cut.last.map(isFrame) == false && cut.filter(isFrame).count == 2,
              "the test cut's square was not left for last with the frame")
        check(model.lastError == nil, "adding the test cut reported: \(model.lastError ?? "")")

        // A pen has no test cut to add.
        model.updateLayer(layer) { $0.pen.usePen() }
        check(pen().tool == .pen && pen().passes == 1 && pen().handwritingMotion, "going back to a pen left the knife's settings")
        let before = model.page.elements.count
        model.addKnifeTestCut()
        check(model.page.elements.count == before, "a test cut was added for a pen")
        check(cuts().count == 4, "back as a pen, the four outlines were drawn as \(cuts().count) strokes")
        return failures
    }
}

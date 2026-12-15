import CNCCore
import SwiftUI

/// The generated drawing on the studio's paper before it is placed, in each pen's
/// colour and width. While a reply is coming in, it fills in as the lines arrive.
struct GeneratedPreview: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var session: GenerateSession
    let layout: StudioSheetLayout

    var body: some View {
        if model.studioPanel == .generate {
            let design = session.preview
            Canvas { context, _ in
                if let design {
                    draw(design, in: &context)
                } else if model.studioElements.isEmpty {
                    context.draw(
                        Text(session.isWorking ? "The drawing appears here as it is drawn" : "Your drawing will appear here")
                            .font(WS.font(13, .medium))
                            .foregroundColor(WS.steel),
                        at: CGPoint(x: layout.sheet.midX, y: layout.sheet.midY)
                    )
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func draw(_ design: GeneratedDesign, in context: inout GraphicsContext) {
        let fit = DesignStudio.generatedFit(design, on: model.page)
        let pens = Dictionary(uniqueKeysWithValues: model.page.layers.map { ($0.id, $0.pen) })
        let fallback = model.page.penLayers.first?.pen
        for (index, strokes) in design.layers.enumerated() where !strokes.isEmpty {
            let pen = (index < session.layerIDs.count ? pens[session.layerIDs[index]] : nil) ?? fallback
            var path = Path()
            for stroke in strokes {
                let points = stroke.map {
                    layout.point(PlotPoint(x: fit.originX + $0.x * fit.scale, y: fit.originY + $0.y * fit.scale))
                }
                path.addLines(points)
            }
            context.stroke(
                path,
                with: .color(pen.map { Color(penHex: $0.colorHex) } ?? WS.ink),
                style: StrokeStyle(
                    lineWidth: PenStroke.lineWidth(
                        tipMm: pen?.tipWidthMm ?? PenPreset.defaultTipWidthMm, scale: layout.scale
                    ),
                    lineCap: .round,
                    lineJoin: .round
                )
            )
        }
    }
}

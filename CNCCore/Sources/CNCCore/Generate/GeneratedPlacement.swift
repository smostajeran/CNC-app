import Foundation

/// Fitting a generated drawing to the page: what to ask for, and where the reply goes.
extension DesignStudio {
    /// The part of the page a generated drawing may fill: the sheet inside its margin.
    public static func generateArea(on page: PageDocument) -> (widthMm: Double, heightMm: Double, marginMm: Double) {
        let format = page.format
        let margin = min(page.editor.marginMm, min(format.widthMm, format.heightMm) / 4)
        return (format.widthMm - 2 * margin, format.heightMm - 2 * margin, margin)
    }

    /// The request for this page: its drawing area and its pens in the order they plot.
    /// `layerIDs` are those pens' layers, for placing the reply.
    public static func generateRequest(
        idea: String,
        style: GenerateStyle,
        on page: PageDocument
    ) -> (request: GenerateRequest, layerIDs: [UUID]) {
        let area = generateArea(on: page)
        let layers = page.penLayers
        let pens = layers.enumerated().map { index, layer in
            GeneratePen(
                number: index + 1,
                name: layer.pen.name,
                tipWidthMm: layer.pen.tipWidthMm,
                colorName: layer.pen.colorName ?? "black"
            )
        }
        return (
            GenerateRequest(idea: idea, style: style, widthMm: area.widthMm, heightMm: area.heightMm, pens: pens),
            layers.map(\.id)
        )
    }

    /// Where a drawing lands on this page: the paper position of its lower-left corner
    /// and its scale. On the paper it was made for that is the margin at full size; on
    /// other paper it is shrunk or grown evenly to fill the area, centred.
    public static func generatedFit(
        _ design: GeneratedDesign,
        on page: PageDocument
    ) -> (scale: Double, originX: Double, originY: Double) {
        let area = generateArea(on: page)
        let scale = min(area.widthMm / max(design.widthMm, 1), area.heightMm / max(design.heightMm, 1))
        return (
            scale,
            area.marginMm + (area.widthMm - design.widthMm * scale) / 2,
            area.marginMm + (area.heightMm - design.heightMm * scale) / 2
        )
    }

    /// One page element for each pen that draws something, placed where the drawing put
    /// its lines. `layerIDs` are the pens' layers in the request's order; a pen whose
    /// layer has since been removed draws on the page's first pen.
    public static func generatedElements(
        _ design: GeneratedDesign,
        name: String,
        on page: PageDocument,
        layerIDs: [UUID]
    ) -> [PageElement] {
        let fit = generatedFit(design, on: page)
        let fallback = page.penLayers.first?.id ?? page.defaultLayerID
        var zOrder = nextZOrder(in: page)
        var elements: [PageElement] = []
        for index in design.layers.indices {
            guard let placed = design.artwork(forPen: index) else { continue }
            let wanted = index < layerIDs.count ? layerIDs[index] : fallback
            let layerID = page.layers.contains { $0.id == wanted } ? wanted : fallback
            elements.append(PageElement(
                name: name,
                kind: .paths(placed.artwork),
                xMm: fit.originX + (placed.originMm.x + placed.artwork.widthMm / 2) * fit.scale,
                yMm: fit.originY + (placed.originMm.y + placed.artwork.heightMm / 2) * fit.scale,
                widthMm: placed.artwork.widthMm * fit.scale,
                heightMm: placed.artwork.heightMm * fit.scale,
                lockAspect: true,
                anchor: .center,
                layerID: layerID,
                zOrder: zOrder
            ))
            zOrder += 1
        }
        return elements
    }
}

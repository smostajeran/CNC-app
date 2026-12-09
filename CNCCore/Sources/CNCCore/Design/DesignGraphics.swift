import Foundation

/// A piece of line art from the built-in library.
public struct DesignGraphic: Identifiable, Sendable {
    public enum Category: String, CaseIterable, Sendable, Identifiable {
        case shapes = "Shapes"
        case nature = "Nature"
        case celebration = "Celebration"
        case frames = "Frames"
        case lines = "Lines"

        public var id: String { rawValue }
    }

    public let id: String
    public let name: String
    public let category: Category
    /// Drawn again for each size instead of stretched: frames, dividers and banners.
    public let adaptive: Bool
    public let defaultWidthMm: Double
    public let defaultHeightMm: Double
    let draw: @Sendable (Double, Double) -> [[PlotPoint]]

    /// The graphic at its default size.
    public var artwork: PathArtwork {
        artwork(widthMm: defaultWidthMm, heightMm: defaultHeightMm)
    }

    /// The graphic drawn for a box `width` × `height` millimetres.
    public func artwork(widthMm width: Double, heightMm height: Double) -> PathArtwork {
        let w = max(width, 1)
        let h = max(height, 1)
        let strokes = draw(w, h).filter { $0.count > 1 }
        return PathArtwork(
            widthMm: w,
            heightMm: h,
            strokes: strokes.map { stroke in
                var flat: [Double] = []
                flat.reserveCapacity(stroke.count * 2)
                for point in stroke {
                    flat.append(PathArtwork.rounded(point.x))
                    flat.append(PathArtwork.rounded(point.y))
                }
                return flat
            },
            generator: adaptive ? id : nil
        )
    }
}

/// The built-in line art: shapes, nature, celebration pieces, frames and dividers.
/// Every graphic is generated from geometry, so it plots as clean single pen lines.
public enum DesignGraphics {
    public static let all: [DesignGraphic] = shapes + nature + celebration + frames + lines

    private static let byID: [String: DesignGraphic] = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    public static func graphic(id: String) -> DesignGraphic? {
        byID[id]
    }

    public static func graphics(in category: DesignGraphic.Category) -> [DesignGraphic] {
        all.filter { $0.category == category }
    }

    // MARK: - Definitions

    /// A graphic designed in its own units and stretched to the size asked for.
    /// `size` is the default length of its longer side in millimetres.
    private static func fixed(
        _ id: String,
        _ name: String,
        _ category: DesignGraphic.Category,
        size: Double = 40,
        _ design: @escaping @Sendable (inout Pen) -> Void
    ) -> DesignGraphic {
        var probe = Pen()
        design(&probe)
        let natural = probe.extent
        let longest = max(natural.width, natural.height, 1e-9)
        return DesignGraphic(
            id: id,
            name: name,
            category: category,
            adaptive: false,
            defaultWidthMm: max(size * natural.width / longest, 1),
            defaultHeightMm: max(size * natural.height / longest, 1)
        ) { w, h in
            var pen = Pen()
            design(&pen)
            return pen.fitted(width: w, height: h)
        }
    }

    /// A graphic drawn in millimetres for the exact size asked for.
    private static func adaptive(
        _ id: String,
        _ name: String,
        _ category: DesignGraphic.Category,
        width: Double,
        height: Double,
        _ design: @escaping @Sendable (inout Pen, Double, Double) -> Void
    ) -> DesignGraphic {
        DesignGraphic(
            id: id,
            name: name,
            category: category,
            adaptive: true,
            defaultWidthMm: width,
            defaultHeightMm: height
        ) { w, h in
            var pen = Pen()
            design(&pen, w, h)
            return pen.finished
        }
    }

    private static let shapes: [DesignGraphic] = makeShapes()

    private static func makeShapes() -> [DesignGraphic] {
        var list: [DesignGraphic] = []
        list.append(fixed("shape.square", "Square", .shapes) { $0.rect(0, 0, 100, 100) })
        list.append(fixed("shape.rounded", "Rounded square", .shapes) { $0.roundedRect(0, 0, 100, 100, radius: 18) })
        list.append(fixed("shape.circle", "Circle", .shapes) { $0.ellipse(50, 50, 50, 50) })
        list.append(fixed("shape.triangle", "Triangle", .shapes) {
            $0.polygon([(0, 0), (100, 0), (50, 86.6)])
        })
        list.append(fixed("shape.diamond", "Diamond", .shapes) {
            $0.polygon([(50, 0), (90, 50), (50, 100), (10, 50)])
        })
        list.append(fixed("shape.hexagon", "Hexagon", .shapes) { $0.regularPolygon(50, 50, 50, sides: 6, rotation: 0) })
        list.append(fixed("shape.star", "Star", .shapes) { $0.star(50, 50, outer: 50, inner: 20, points: 5) })
        list.append(fixed("shape.burst", "Burst", .shapes) { $0.star(50, 50, outer: 50, inner: 40, points: 16) })
        list.append(fixed("shape.sparkle", "Sparkle", .shapes) { pen in
            // Four points drawn in with curves, like a twinkle.
            let tips: [(Double, Double)] = [(50, 100), (100, 50), (50, 0), (0, 50)]
            pen.move(tips[0].0, tips[0].1)
            for index in 1...4 {
                let tip = tips[index % 4]
                pen.quad(50, 50, tip.0, tip.1)
            }
        })
        list.append(fixed("shape.heart", "Heart", .shapes) { pen in
            var points: [(Double, Double)] = []
            for step in 0...72 {
                let t = Double(step) / 72 * 2 * Double.pi
                let x = 16 * pow(sin(t), 3)
                let y = 13 * cos(t) - 5 * cos(2 * t) - 2 * cos(3 * t) - cos(4 * t)
                points.append((x, y))
            }
            pen.polyline(points)
        })
        list.append(fixed("shape.arrow", "Arrow", .shapes, size: 50) {
            $0.polygon([(0, 30), (62, 30), (62, 0), (100, 50), (62, 100), (62, 70), (0, 70)])
        })
        list.append(fixed("shape.bubble", "Speech bubble", .shapes, size: 50) { pen in
            pen.move(86, 25)
            pen.arc(86, 39, 14, from: -90, to: 0)
            pen.line(100, 86)
            pen.arc(86, 86, 14, from: 0, to: 90)
            pen.line(14, 100)
            pen.arc(14, 86, 14, from: 90, to: 180)
            pen.line(0, 39)
            pen.arc(14, 39, 14, from: 180, to: 270)
            pen.line(22, 25)
            pen.line(16, 0)
            pen.line(44, 25)
            pen.close()
        })
        list.append(fixed("shape.cloud", "Cloud", .shapes, size: 50) { pen in
            pen.unionOutline(
                circles: [(24, 34, 20), (46, 56, 24), (70, 48, 20), (82, 30, 16)],
                rects: [(24, 14, 82, 40)]
            )
        })
        list.append(fixed("shape.moon", "Moon", .shapes) { pen in
            pen.arc(50, 50, 50, from: 77.4, to: 282.6)
            pen.arcBackward(84, 50, 54, from: 244.65, to: 115.35)
            pen.close()
        })
        list.append(fixed("shape.sun", "Sun", .shapes) { pen in
            pen.ellipse(50, 50, 24, 24)
            for ray in 0..<12 {
                let angle = Double(ray) / 12 * 2 * Double.pi
                let long = ray % 2 == 0
                pen.segment(
                    50 + 32 * cos(angle), 50 + 32 * sin(angle),
                    50 + (long ? 50 : 42) * cos(angle), 50 + (long ? 50 : 42) * sin(angle)
                )
            }
        })
        list.append(fixed("shape.smile", "Smile", .shapes) { pen in
            pen.ellipse(50, 50, 50, 50)
            pen.ellipse(33, 62, 4, 6)
            pen.ellipse(67, 62, 4, 6)
            pen.lift()
            pen.arc(50, 50, 27, from: 205, to: 335)
        })
        return list
    }

    private static let nature: [DesignGraphic] = makeNature()

    private static func makeNature() -> [DesignGraphic] {
        var list: [DesignGraphic] = []
        list.append(fixed("nature.flower", "Flower", .nature) { pen in
            var points: [(Double, Double)] = []
            for step in 0...144 {
                let t = Double(step) / 144 * 2 * Double.pi
                let radius = 50 * (0.62 + 0.38 * cos(6 * t))
                points.append((50 + radius * cos(t), 50 + radius * sin(t)))
            }
            pen.polyline(points)
            pen.ellipse(50, 50, 11, 11)
        })
        list.append(fixed("nature.bloom", "Flower on a stem", .nature, size: 56) { pen in
            var points: [(Double, Double)] = []
            for step in 0...120 {
                let t = Double(step) / 120 * 2 * Double.pi
                let radius = 34 * (0.6 + 0.4 * cos(5 * t + Double.pi / 2))
                points.append((50 + radius * cos(t), 150 + radius * sin(t)))
            }
            pen.polyline(points)
            pen.ellipse(50, 150, 7, 7)
            pen.move(50, 118)
            pen.cubic(46, 86, 56, 50, 50, 0)
            pen.leaf(from: (50, 58), to: (88, 90), bulge: 0.34, vein: true)
            pen.leaf(from: (51, 36), to: (12, 64), bulge: 0.34, vein: true)
        })
        list.append(fixed("nature.leaf", "Leaf", .nature, size: 44) { pen in
            pen.leaf(from: (50, 14), to: (50, 180), bulge: 0.42, vein: true)
            pen.segment(50, 0, 50, 14)
            for rib in 1...4 {
                let y = 14 + Double(rib) * 30
                let reach = 26 - abs(Double(rib) - 2.5) * 5
                pen.segment(50, y, 50 + reach, y + 20)
                pen.segment(50, y, 50 - reach, y + 20)
            }
        })
        list.append(fixed("nature.branch", "Leafy branch", .nature, size: 70) { pen in
            let stem: (Double) -> (Double, Double) = { t in
                (t * 170, 30 + 34 * sin(t * Double.pi))
            }
            pen.plot(steps: 30) { stem($0) }
            for index in 1...7 {
                let t = Double(index) / 8
                let base = stem(t)
                let ahead = stem(t + 0.02)
                let heading = atan2(ahead.1 - base.1, ahead.0 - base.0)
                let side: Double = index % 2 == 0 ? 1 : -1
                let angle = heading + side * 0.85
                let length = 44 - abs(t - 0.5) * 22
                let tip = (base.0 + length * cos(angle), base.1 + length * sin(angle))
                pen.leaf(from: base, to: tip, bulge: 0.36, vein: false)
            }
            let end = stem(1)
            pen.leaf(from: end, to: (end.0 + 34, end.1 - 8), bulge: 0.36, vein: false)
        })
        list.append(fixed("nature.wreath", "Wreath", .nature, size: 60) { pen in
            // Two sprays of leaves that meet at the bottom and leave a gap at the top.
            for side in [-1.0, 1.0] {
                var ring: [(Double, Double)] = []
                for step in 0...40 {
                    let angle = -Double.pi / 2 + side * (0.12 + Double(step) / 40 * 2.75)
                    ring.append((50 + 40 * cos(angle), 50 + 40 * sin(angle)))
                }
                pen.polyline(ring)
                for index in 0..<9 {
                    let angle = -Double.pi / 2 + side * (0.3 + Double(index) / 9 * 2.55)
                    let base = (50 + 40 * cos(angle), 50 + 40 * sin(angle))
                    let tangent = angle + side * Double.pi / 2
                    for lean in [-0.75, 0.75] {
                        let direction = tangent + lean
                        pen.leaf(
                            from: base,
                            to: (base.0 + 15 * cos(direction), base.1 + 15 * sin(direction)),
                            bulge: 0.38,
                            vein: false
                        )
                    }
                }
            }
        })
        list.append(fixed("nature.tree", "Pine tree", .nature, size: 44) { pen in
            pen.polyline([
                (42, 0), (42, 22), (4, 22), (30, 58), (14, 58), (36, 92), (24, 92), (50, 132),
                (76, 92), (64, 92), (86, 58), (70, 58), (96, 22), (58, 22), (58, 0), (42, 0),
            ])
        })
        list.append(fixed("nature.mountains", "Mountains", .nature, size: 60) { pen in
            pen.polyline([(0, 0), (34, 46), (48, 28), (70, 60), (112, 0)])
            pen.polyline([(22, 30), (28, 22), (34, 30), (40, 22), (45, 31)])
            pen.polyline([(60, 46), (66, 38), (71, 46), (77, 38), (80, 46)])
            pen.segment(0, 0, 120, 0)
        })
        list.append(fixed("nature.waves", "Waves", .nature, size: 60) { pen in
            for row in 0..<3 {
                let y = Double(row) * 14
                let phase = Double(row) * 1.1
                pen.plot(steps: 60) { t in
                    let lift = 4 * sin(t * 6 * Double.pi + phase)
                    return (t * 120, y + lift)
                }
            }
        })
        list.append(fixed("nature.snowflake", "Snowflake", .nature) { pen in
            for arm in 0..<6 {
                let angle = Double(arm) / 6 * 2 * Double.pi
                let along: (Double) -> (Double, Double) = { r in
                    (50 + r * cos(angle), 50 + r * sin(angle))
                }
                pen.segment(50, 50, along(50).0, along(50).1)
                for (distance, length) in [(22.0, 12.0), (36.0, 9.0)] {
                    let base = along(distance)
                    for lean in [-1.0, 1.0] {
                        let direction = angle + lean * Double.pi / 3.2
                        pen.segment(
                            base.0, base.1,
                            base.0 + length * cos(direction), base.1 + length * sin(direction)
                        )
                    }
                }
            }
        })
        return list
    }

    private static let celebration: [DesignGraphic] = makeCelebration()

    private static func makeCelebration() -> [DesignGraphic] {
        var list: [DesignGraphic] = []
        list.append(fixed("party.balloon", "Balloon", .celebration, size: 56) { pen in
            pen.ellipse(50, 172, 42, 52)
            pen.polygon([(50, 120), (43, 110), (57, 110)])
            pen.move(50, 110)
            pen.cubic(34, 80, 66, 50, 50, 0)
            pen.lift()
            pen.arc(50, 172, 30, from: 110, to: 160)
        })
        list.append(fixed("party.balloons", "Balloons", .celebration, size: 60) { pen in
            let balloons: [(Double, Double, Double)] = [(34, 150, -0.25), (66, 164, 0.12), (100, 148, 0.3)]
            for (x, y, lean) in balloons {
                pen.ellipse(x, y, 24, 30)
                let knot = (x, y - 30)
                pen.polygon([knot, (x - 4, y - 36), (x + 4, y - 36)])
                pen.move(x, y - 36)
                pen.cubic(x - lean * 30, y - 80, 66 + lean * 30, 60, 66, 0)
            }
        })
        list.append(fixed("party.gift", "Gift", .celebration, size: 42) { pen in
            pen.rect(8, 0, 92, 62)
            pen.rect(0, 62, 100, 82)
            pen.segment(42, 0, 42, 82)
            pen.segment(58, 0, 58, 82)
            pen.move(50, 82)
            pen.cubic(20, 112, 6, 92, 50, 82)
            pen.move(50, 82)
            pen.cubic(80, 112, 94, 92, 50, 82)
        })
        list.append(fixed("party.cake", "Cake", .celebration, size: 46) { pen in
            pen.rect(4, 0, 96, 34)
            pen.rect(16, 34, 84, 62)
            pen.plot(steps: 40) { t in
                let lift = 4 * sin(t * 8 * Double.pi)
                return (4 + t * 92, 24 + lift)
            }
            pen.plot(steps: 30) { t in
                let lift = 3.5 * sin(t * 6 * Double.pi)
                return (16 + t * 68, 53 + lift)
            }
            for x in [34.0, 50.0, 66.0] {
                pen.rect(x - 2.5, 62, x + 2.5, 82)
                pen.move(x, 84)
                pen.cubic(x - 7, 92, x - 2, 98, x, 104)
                pen.cubic(x + 2, 98, x + 7, 92, x, 84)
            }
        })
        list.append(fixed("party.crown", "Crown", .celebration, size: 44) { pen in
            pen.polyline([
                (6, 14), (0, 62), (26, 34), (50, 68), (74, 34), (100, 62), (94, 14), (6, 14),
            ])
            pen.rect(6, 0, 94, 14)
            pen.ellipse(0, 66, 4, 4)
            pen.ellipse(50, 72, 4, 4)
            pen.ellipse(100, 66, 4, 4)
        })
        list.append(fixed("party.rings", "Rings", .celebration, size: 44) { pen in
            pen.ellipse(34, 32, 32, 32)
            pen.ellipse(74, 32, 32, 32)
            pen.polygon([(27, 64), (34, 76), (41, 64)])
        })
        list.append(fixed("party.note", "Music notes", .celebration) { pen in
            pen.ellipse(16, 12, 16, 11)
            pen.ellipse(76, 24, 16, 11)
            pen.segment(32, 12, 32, 96)
            pen.segment(92, 24, 92, 108)
            pen.segment(32, 96, 92, 108)
            pen.segment(32, 82, 92, 94)
        })
        list.append(adaptive("party.bunting", "Bunting", .celebration, width: 120, height: 22) { pen, w, h in
            let sag = h * 0.32
            let string: (Double) -> (Double, Double) = { t in
                (t * w, h - sag * 4 * t * (1 - t))
            }
            pen.plot(steps: 40) { string($0) }
            let count = max(3, Int((w / max(h * 0.62, 6)).rounded()))
            let slot = 1 / Double(count)
            for index in 0..<count {
                let left = string((Double(index) + 0.1) * slot)
                let right = string((Double(index) + 0.9) * slot)
                let middle = ((left.0 + right.0) / 2, (left.1 + right.1) / 2 - h * 0.62)
                pen.polyline([left, middle, right])
            }
        })
        list.append(adaptive("party.banner", "Banner", .celebration, width: 110, height: 22) { pen, w, h in
            let tail = min(h * 0.7, w * 0.14)
            let fold = tail * 0.45
            let drop = h * 0.18
            pen.rect(tail, drop, w - tail, h)
            pen.polyline([(tail, drop), (tail + fold, 0), (tail + fold, drop)])
            pen.polyline([(w - tail, drop), (w - tail - fold, 0), (w - tail - fold, drop)])
            pen.polyline([
                (tail + fold, 0), (0, 0), (tail * 0.4, (h - drop) / 2), (0, h - drop), (tail, h - drop),
            ])
            pen.polyline([
                (w - tail - fold, 0), (w, 0), (w - tail * 0.4, (h - drop) / 2), (w, h - drop), (w - tail, h - drop),
            ])
        })
        return list
    }

    private static let frames: [DesignGraphic] = makeFrames()

    private static func makeFrames() -> [DesignGraphic] {
        var list: [DesignGraphic] = []
        list.append(adaptive("frame.simple", "Border", .frames, width: 120, height: 80) { pen, w, h in
            pen.rect(0, 0, w, h)
        })
        list.append(adaptive("frame.double", "Double border", .frames, width: 120, height: 80) { pen, w, h in
            let gap = min(2.5, min(w, h) * 0.08)
            pen.rect(0, 0, w, h)
            pen.rect(gap, gap, w - gap, h - gap)
        })
        list.append(adaptive("frame.rounded", "Rounded border", .frames, width: 120, height: 80) { pen, w, h in
            pen.roundedRect(0, 0, w, h, radius: min(max(min(w, h) * 0.1, 3), 12))
        })
        list.append(adaptive("frame.scalloped", "Scalloped border", .frames, width: 120, height: 80) { pen, w, h in
            let depth = min(max(min(w, h) * 0.035, 1.5), 4)
            let inner = (x0: depth, y0: depth, x1: w - depth, y1: h - depth)
            let across = max(2, Int(((inner.x1 - inner.x0) / (depth * 2.4)).rounded()))
            let up = max(2, Int(((inner.y1 - inner.y0) / (depth * 2.4)).rounded()))
            pen.move(inner.x0, inner.y0)
            pen.scallops(to: (inner.x1, inner.y0), count: across, depth: depth)
            pen.scallops(to: (inner.x1, inner.y1), count: up, depth: depth)
            pen.scallops(to: (inner.x0, inner.y1), count: across, depth: depth)
            pen.scallops(to: (inner.x0, inner.y0), count: up, depth: depth)
        })
        list.append(adaptive("frame.corners", "Corner marks", .frames, width: 120, height: 80) { pen, w, h in
            let arm = min(w, h) * 0.18
            let inset = min(arm * 0.22, 3)
            let corners: [(Double, Double, Double, Double)] = [
                (0, 0, 1, 1), (w, 0, -1, 1), (w, h, -1, -1), (0, h, 1, -1),
            ]
            for (cx, cy, dx, dy) in corners {
                let ax = cx + dx * arm
                let ay = cy + dy * arm
                pen.polyline([(ax, cy), (cx, cy), (cx, ay)])
                let ix = cx + dx * inset
                let iy = cy + dy * inset
                let bx = cx + dx * arm * 0.7
                let by = cy + dy * arm * 0.7
                pen.polyline([(bx, iy), (ix, iy), (ix, by)])
            }
        })
        list.append(adaptive("frame.notched", "Notched border", .frames, width: 120, height: 80) { pen, w, h in
            let r = min(max(min(w, h) * 0.08, 3), 9)
            pen.move(r, 0)
            pen.line(w - r, 0)
            pen.arcBackward(w, 0, r, from: 180, to: 90)
            pen.line(w, h - r)
            pen.arcBackward(w, h, r, from: 270, to: 180)
            pen.line(r, h)
            pen.arcBackward(0, h, r, from: 360, to: 270)
            pen.line(0, r)
            pen.arcBackward(0, 0, r, from: 90, to: 0)
            let gap = r * 0.45
            pen.rect(r + gap, r + gap, w - r - gap, h - r - gap)
        })
        list.append(adaptive("frame.dashed", "Dashed border", .frames, width: 120, height: 80) { pen, w, h in
            pen.dashed(from: (0, 0), to: (w, 0), dash: 5, gap: 3)
            pen.dashed(from: (w, 0), to: (w, h), dash: 5, gap: 3)
            pen.dashed(from: (w, h), to: (0, h), dash: 5, gap: 3)
            pen.dashed(from: (0, h), to: (0, 0), dash: 5, gap: 3)
        })
        return list
    }

    private static let lines: [DesignGraphic] = makeLines()

    private static func makeLines() -> [DesignGraphic] {
        var list: [DesignGraphic] = []
        list.append(adaptive("line.straight", "Line", .lines, width: 100, height: 2) { pen, w, h in
            pen.segment(0, h / 2, w, h / 2)
        })
        list.append(adaptive("line.dashed", "Dashed line", .lines, width: 100, height: 2) { pen, w, h in
            pen.dashed(from: (0, h / 2), to: (w, h / 2), dash: 5, gap: 3)
        })
        list.append(adaptive("line.dotted", "Dotted line", .lines, width: 100, height: 2) { pen, w, h in
            let radius = min(h / 2, 0.8)
            let count = max(2, Int((w / 5).rounded()))
            for index in 0...count {
                let x = radius + (w - 2 * radius) * Double(index) / Double(count)
                pen.ellipse(x, h / 2, radius, radius, steps: 12)
            }
        })
        list.append(adaptive("line.wavy", "Wavy line", .lines, width: 100, height: 6) { pen, w, h in
            let waves = max(2, Int((w / max(h * 2.4, 6)).rounded()))
            let steps = waves * 16
            let turns = Double(waves) * 2 * Double.pi
            pen.plot(steps: steps) { t in
                let lift = h / 2 * sin(t * turns)
                return (t * w, h / 2 + lift)
            }
        })
        list.append(adaptive("line.zigzag", "Zigzag", .lines, width: 100, height: 6) { pen, w, h in
            let teeth = max(2, Int((w / max(h * 1.4, 4)).rounded()))
            var points: [(Double, Double)] = []
            for step in 0...(teeth * 2) {
                let x = w * Double(step) / Double(teeth * 2)
                points.append((x, step % 2 == 0 ? 0 : h))
            }
            pen.polyline(points)
        })
        list.append(adaptive("line.scallop", "Scalloped line", .lines, width: 100, height: 5) { pen, w, h in
            let count = max(2, Int((w / max(h * 2, 5)).rounded()))
            pen.move(0, h)
            pen.scallops(to: (w, h), count: count, depth: h)
        })
        list.append(adaptive("line.diamond", "Diamond divider", .lines, width: 100, height: 8) { pen, w, h in
            let half = h / 2
            let gap = half * 1.6
            pen.segment(0, half, w / 2 - gap, half)
            pen.segment(w / 2 + gap, half, w, half)
            pen.polygon([(w / 2 - half, half), (w / 2, h), (w / 2 + half, half), (w / 2, 0)])
        })
        list.append(adaptive("line.heart", "Heart divider", .lines, width: 100, height: 10) { pen, w, h in
            let half = h / 2
            let gap = h * 0.85
            pen.segment(0, half, w / 2 - gap, half)
            pen.segment(w / 2 + gap, half, w, half)
            var points: [(Double, Double)] = []
            for step in 0...48 {
                let t = Double(step) / 48 * 2 * Double.pi
                let x = 16 * pow(sin(t), 3)
                let y = 13 * cos(t) - 5 * cos(2 * t) - 2 * cos(3 * t) - cos(4 * t)
                points.append((w / 2 + x / 32 * h * 1.1, half + (y + 2.5) / 29 * h))
            }
            pen.polyline(points)
        })
        list.append(adaptive("line.loop", "Looped line", .lines, width: 100, height: 10) { pen, w, h in
            // A straight line that turns one cursive loop in the middle.
            let reach = min(h * 1.3, w * 0.3)
            let a = reach / Double.pi
            let b = a * 2.6
            var points: [(Double, Double)] = [(0, 0)]
            for step in 0...48 {
                let angle = Double(step) / 48 * 2 * Double.pi
                let x = w / 2 + a * (angle - Double.pi) + b * sin(angle)
                points.append((x, h / 2 * (1 - cos(angle))))
            }
            points.append((w, 0))
            pen.polyline(points)
        })
        return list
    }
}

/// Collects strokes for a library graphic. Coordinates are Y up.
struct Pen {
    private(set) var strokes: [[PlotPoint]] = []
    private var current: [PlotPoint] = []

    init() {}

    private mutating func flush() {
        if current.count > 1 { strokes.append(current) }
        current = []
    }

    /// Ends the current stroke, so the next arc or curve starts a new one.
    mutating func lift() {
        flush()
    }

    /// Every stroke drawn so far, including one still in progress.
    var finished: [[PlotPoint]] {
        current.count > 1 ? strokes + [current] : strokes
    }

    var extent: (width: Double, height: Double) {
        let all = finished
        guard let first = all.first?.first else { return (0, 0) }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for stroke in all {
            for point in stroke {
                minX = min(minX, point.x); maxX = max(maxX, point.x)
                minY = min(minY, point.y); maxY = max(maxY, point.y)
            }
        }
        return (maxX - minX, maxY - minY)
    }

    mutating func move(_ x: Double, _ y: Double) {
        flush()
        current = [PlotPoint(x: x, y: y)]
    }

    mutating func line(_ x: Double, _ y: Double) {
        current.append(PlotPoint(x: x, y: y))
    }

    mutating func close() {
        if let first = current.first { current.append(first) }
        flush()
    }

    mutating func segment(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
        move(x0, y0)
        line(x1, y1)
        flush()
    }

    mutating func polyline(_ points: [(Double, Double)]) {
        guard let first = points.first else { return }
        move(first.0, first.1)
        for point in points.dropFirst() { line(point.0, point.1) }
        flush()
    }

    /// Draws a stroke through `steps + 1` samples of `curve`, which is given 0...1.
    mutating func plot(steps: Int, _ curve: (Double) -> (Double, Double)) {
        var points: [(Double, Double)] = []
        points.reserveCapacity(steps + 1)
        for step in 0...steps {
            points.append(curve(Double(step) / Double(steps)))
        }
        polyline(points)
    }

    mutating func polygon(_ points: [(Double, Double)]) {
        guard let first = points.first else { return }
        polyline(points + [first])
    }

    mutating func rect(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
        polygon([(x0, y0), (x1, y0), (x1, y1), (x0, y1)])
    }

    mutating func roundedRect(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, radius: Double) {
        let r = min(radius, (x1 - x0) / 2, (y1 - y0) / 2)
        move(x0 + r, y0)
        line(x1 - r, y0)
        arc(x1 - r, y0 + r, r, from: -90, to: 0)
        line(x1, y1 - r)
        arc(x1 - r, y1 - r, r, from: 0, to: 90)
        line(x0 + r, y1)
        arc(x0 + r, y1 - r, r, from: 90, to: 180)
        line(x0, y0 + r)
        arc(x0 + r, y0 + r, r, from: 180, to: 270)
        close()
    }

    mutating func ellipse(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double, steps: Int = 48) {
        move(cx + rx, cy)
        for step in 1...steps {
            let t = Double(step) / Double(steps) * 2 * Double.pi
            line(cx + rx * cos(t), cy + ry * sin(t))
        }
        flush()
    }

    /// Continues the current stroke along a circle, counter-clockwise, angles in degrees.
    mutating func arc(_ cx: Double, _ cy: Double, _ r: Double, from start: Double, to end: Double) {
        sweep(cx, cy, r, from: start, to: end)
    }

    /// Continues the current stroke along a circle, clockwise: `start` is larger than `end`.
    mutating func arcBackward(_ cx: Double, _ cy: Double, _ r: Double, from start: Double, to end: Double) {
        sweep(cx, cy, r, from: start, to: end)
    }

    private mutating func sweep(_ cx: Double, _ cy: Double, _ r: Double, from start: Double, to end: Double) {
        let steps = max(4, Int(abs(end - start) / 7.5))
        for step in 0...steps {
            let angle = (start + (end - start) * Double(step) / Double(steps)) * Double.pi / 180
            let point = PlotPoint(x: cx + r * cos(angle), y: cy + r * sin(angle))
            if step == 0, current.isEmpty {
                current = [point]
            } else if step == 0, let last = current.last, hypot(last.x - point.x, last.y - point.y) < 1e-6 {
                continue
            } else {
                current.append(point)
            }
        }
    }

    mutating func cubic(
        _ c1x: Double, _ c1y: Double,
        _ c2x: Double, _ c2y: Double,
        _ x: Double, _ y: Double,
        steps: Int = 16
    ) {
        guard let start = current.last else { return }
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            let u = 1 - t
            line(
                u * u * u * start.x + 3 * u * u * t * c1x + 3 * u * t * t * c2x + t * t * t * x,
                u * u * u * start.y + 3 * u * u * t * c1y + 3 * u * t * t * c2y + t * t * t * y
            )
        }
    }

    mutating func quad(_ cx: Double, _ cy: Double, _ x: Double, _ y: Double, steps: Int = 12) {
        guard let start = current.last else { return }
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            let u = 1 - t
            line(
                u * u * start.x + 2 * u * t * cx + t * t * x,
                u * u * start.y + 2 * u * t * cy + t * t * y
            )
        }
    }

    mutating func regularPolygon(_ cx: Double, _ cy: Double, _ r: Double, sides: Int, rotation: Double) {
        var corners: [(Double, Double)] = []
        for index in 0..<sides {
            let angle = rotation + Double(index) / Double(sides) * 2 * Double.pi
            corners.append((cx + r * cos(angle), cy + r * sin(angle)))
        }
        polygon(corners)
    }

    mutating func star(_ cx: Double, _ cy: Double, outer: Double, inner: Double, points: Int) {
        var corners: [(Double, Double)] = []
        for index in 0..<(points * 2) {
            let angle = Double.pi / 2 + Double(index) / Double(points * 2) * 2 * Double.pi
            let radius = index % 2 == 0 ? outer : inner
            corners.append((cx + radius * cos(angle), cy + radius * sin(angle)))
        }
        polygon(corners)
    }

    /// An almond-shaped leaf between two points, with an optional centre vein.
    mutating func leaf(from base: (Double, Double), to tip: (Double, Double), bulge: Double, vein: Bool) {
        let dx = tip.0 - base.0
        let dy = tip.1 - base.1
        let nx = -dy * bulge
        let ny = dx * bulge
        let mid = (base.0 + dx * 0.45, base.1 + dy * 0.45)
        move(base.0, base.1)
        quad(mid.0 + nx, mid.1 + ny, tip.0, tip.1)
        quad(mid.0 - nx, mid.1 - ny, base.0, base.1)
        flush()
        if vein { segment(base.0, base.1, base.0 + dx * 0.86, base.1 + dy * 0.86) }
    }

    /// Continues the stroke with `count` half-circles bulging to the right of the direction of travel.
    mutating func scallops(to end: (Double, Double), count: Int, depth: Double) {
        guard let start = current.last, count > 0 else { return }
        let dx = (end.0 - start.x) / Double(count)
        let dy = (end.1 - start.y) / Double(count)
        let length = hypot(dx, dy)
        guard length > 1e-9 else { return }
        // Right of the direction of travel, which is outward on a frame drawn counter-clockwise.
        let nx = dy / length
        let ny = -dx / length
        for index in 0..<count {
            let ax = start.x + dx * Double(index)
            let ay = start.y + dy * Double(index)
            for step in 1...8 {
                let t = Double(step) / 8
                let lift = sin(t * Double.pi) * depth
                line(ax + dx * t + nx * lift, ay + dy * t + ny * lift)
            }
        }
    }

    mutating func dashed(from start: (Double, Double), to end: (Double, Double), dash: Double, gap: Double) {
        let length = hypot(end.0 - start.0, end.1 - start.1)
        guard length > 1e-9 else { return }
        // Whole dashes, with a dash at both ends.
        let count = max(1, Int(((length + gap) / (dash + gap)).rounded()))
        let dashLength = count == 1 ? length : (length - gap * Double(count - 1)) / Double(count)
        let ux = (end.0 - start.0) / length
        let uy = (end.1 - start.1) / length
        for index in 0..<count {
            let from = Double(index) * (dashLength + gap)
            segment(
                start.0 + ux * from, start.1 + uy * from,
                start.0 + ux * (from + dashLength), start.1 + uy * (from + dashLength)
            )
        }
    }

    /// The outline of several overlapping circles and rectangles drawn as one shape.
    mutating func unionOutline(
        circles: [(Double, Double, Double)],
        rects: [(Double, Double, Double, Double)]
    ) {
        func insideOther(_ x: Double, _ y: Double, circle skipCircle: Int?, rect skipRect: Int?) -> Bool {
            for (index, circle) in circles.enumerated() where index != skipCircle {
                if hypot(x - circle.0, y - circle.1) < circle.2 - 1e-6 { return true }
            }
            for (index, rect) in rects.enumerated() where index != skipRect {
                if x > rect.0 + 1e-6, x < rect.2 - 1e-6, y > rect.1 + 1e-6, y < rect.3 - 1e-6 { return true }
            }
            return false
        }
        func emit(_ points: [(Double, Double)], circle: Int?, rect: Int?) {
            var run: [(Double, Double)] = []
            for point in points {
                if insideOther(point.0, point.1, circle: circle, rect: rect) {
                    if run.count > 1 { polyline(run) }
                    run = []
                } else {
                    run.append(point)
                }
            }
            if run.count > 1 { polyline(run) }
        }
        for (index, circle) in circles.enumerated() {
            // Start where the circle is hidden when it can, so a visible arc is not split in two.
            let samples = 180
            var offset = 0
            for step in 0..<samples {
                let angle = Double(step) / Double(samples) * 2 * Double.pi
                if insideOther(circle.0 + circle.2 * cos(angle), circle.1 + circle.2 * sin(angle), circle: index, rect: nil) {
                    offset = step
                    break
                }
            }
            var ring: [(Double, Double)] = []
            for step in 0...samples {
                let angle = Double(step + offset) / Double(samples) * 2 * Double.pi
                ring.append((circle.0 + circle.2 * cos(angle), circle.1 + circle.2 * sin(angle)))
            }
            emit(ring, circle: index, rect: nil)
        }
        for (index, rect) in rects.enumerated() {
            let corners = [(rect.0, rect.1), (rect.2, rect.1), (rect.2, rect.3), (rect.0, rect.3), (rect.0, rect.1)]
            for side in 0..<4 {
                let a = corners[side]
                let b = corners[side + 1]
                var edge: [(Double, Double)] = []
                for step in 0...60 {
                    let t = Double(step) / 60
                    edge.append((a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t))
                }
                emit(edge, circle: nil, rect: index)
            }
        }
    }

    /// The strokes moved and stretched so their bounds fill a box `width` × `height`.
    func fitted(width: Double, height: Double) -> [[PlotPoint]] {
        let all = finished
        guard let first = all.first?.first else { return [] }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for stroke in all {
            for point in stroke {
                minX = min(minX, point.x); maxX = max(maxX, point.x)
                minY = min(minY, point.y); maxY = max(maxY, point.y)
            }
        }
        let sx = maxX - minX > 1e-9 ? width / (maxX - minX) : 1
        let sy = maxY - minY > 1e-9 ? height / (maxY - minY) : 1
        return all.map { stroke in
            stroke.map { PlotPoint(x: ($0.x - minX) * sx, y: ($0.y - minY) * sy) }
        }
    }
}

import Foundation

/// A grayscale bitmap. Row 0 is the top row; 0 is black and 255 is white.
public struct GrayImage: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let pixels: [UInt8]

    public init?(width: Int, height: Int, pixels: [UInt8]) {
        guard width > 0, height > 0, pixels.count == width * height else { return nil }
        self.width = width
        self.height = height
        self.pixels = pixels
    }
}

public struct ImageTraceOptions: Equatable, Sendable {
    public enum Mode: String, CaseIterable, Sendable, Identifiable {
        /// Draws around the edge of each dark area.
        case outline
        /// Draws one line along the middle of each dark stroke.
        case centerline

        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .outline: return "Outline"
            case .centerline: return "Single line"
            }
        }
    }

    public var mode: Mode
    /// Brightness below which a pixel counts as ink, 0…1. `nil` picks it from the picture.
    public var threshold: Double?
    /// Trace the light areas instead of the dark ones.
    public var invert: Bool
    /// Outlines enclosing fewer pixels than this, and single lines shorter than this
    /// many pixels, are dropped as specks.
    public var speckleSizePx: Double
    /// How far, in pixels, a traced line may stray from the pixels it follows.
    public var tolerancePx: Double

    public init(
        mode: Mode = .outline,
        threshold: Double? = nil,
        invert: Bool = false,
        speckleSizePx: Double = 8,
        tolerancePx: Double = 0.6
    ) {
        self.mode = mode
        self.threshold = threshold
        self.invert = invert
        self.speckleSizePx = speckleSizePx
        self.tolerancePx = tolerancePx
    }
}

/// Turns a picture into pen strokes. It suits dark drawings, lettering, logos and
/// signatures on a light background; it does not shade photographs.
public enum ImageTracer {
    /// The picture's strokes scaled so the whole bitmap would be `widthMm` wide, cropped
    /// to what was traced. `nil` when nothing in the picture counts as ink.
    public static func trace(
        _ image: GrayImage,
        options: ImageTraceOptions = ImageTraceOptions(),
        widthMm: Double
    ) -> PathArtwork? {
        guard widthMm > 0 else { return nil }
        let mask = inkMask(image, options: options)
        let pixelPaths: [[PlotPoint]]
        switch options.mode {
        case .outline:
            pixelPaths = outlines(mask: mask, width: image.width, height: image.height, options: options)
        case .centerline:
            pixelPaths = centerlines(mask: mask, width: image.width, height: image.height, options: options)
        }
        let scale = widthMm / Double(image.width)
        let top = Double(image.height)
        let strokes = pixelPaths.map { path in
            path.map { PlotPoint(x: $0.x * scale, y: (top - $0.y) * scale) }
        }
        return PathArtwork(fitting: strokes)
    }

    /// The brightness, 0…255, that best separates the picture's dark and light pixels
    /// (Otsu's method).
    public static func automaticThreshold(_ image: GrayImage) -> Int {
        var histogram = [Int](repeating: 0, count: 256)
        for value in image.pixels { histogram[Int(value)] += 1 }
        let total = Double(image.pixels.count)
        var sumAll = 0.0
        for level in 0..<256 { sumAll += Double(level) * Double(histogram[level]) }
        var weightBelow = 0.0
        var sumBelow = 0.0
        var best = 127
        var bestVariance = -1.0
        for level in 0..<256 {
            weightBelow += Double(histogram[level])
            guard weightBelow > 0 else { continue }
            let weightAbove = total - weightBelow
            guard weightAbove > 0 else { break }
            sumBelow += Double(level) * Double(histogram[level])
            let meanBelow = sumBelow / weightBelow
            let meanAbove = (sumAll - sumBelow) / weightAbove
            let variance = weightBelow * weightAbove * (meanBelow - meanAbove) * (meanBelow - meanAbove)
            if variance > bestVariance {
                bestVariance = variance
                best = level
            }
        }
        return best
    }

    /// The share of the picture that counts as ink with `options`, 0…1.
    public static func inkCoverage(_ image: GrayImage, options: ImageTraceOptions = ImageTraceOptions()) -> Double {
        let mask = inkMask(image, options: options)
        return Double(mask.reduce(0) { $0 + ($1 ? 1 : 0) }) / Double(mask.count)
    }

    static func inkMask(_ image: GrayImage, options: ImageTraceOptions) -> [Bool] {
        let cutoff: Int
        if let threshold = options.threshold {
            cutoff = Int((min(max(threshold, 0), 1) * 255).rounded())
        } else {
            cutoff = automaticThreshold(image)
        }
        return image.pixels.map { (Int($0) <= cutoff) != options.invert }
    }

    // MARK: - Outline

    /// Closed loops around every ink area, in pixel coordinates with Y down.
    static func outlines(mask: [Bool], width: Int, height: Int, options: ImageTraceOptions) -> [[PlotPoint]] {
        func ink(_ x: Int, _ y: Int) -> Bool {
            x >= 0 && y >= 0 && x < width && y < height && mask[y * width + x]
        }
        // Each boundary between an ink pixel and a clear one is a unit edge on the grid
        // of pixel corners, directed so the ink lies on its right. Edges are keyed by the
        // corner they start from; a corner starts at most two.
        let stride = width + 1
        var outgoing = [Int: [Int]]()
        func add(_ fromX: Int, _ fromY: Int, _ toX: Int, _ toY: Int) {
            outgoing[fromY * stride + fromX, default: []].append(toY * stride + toX)
        }
        for y in 0..<height {
            for x in 0..<width where mask[y * width + x] {
                if !ink(x, y - 1) { add(x, y, x + 1, y) }
                if !ink(x + 1, y) { add(x + 1, y, x + 1, y + 1) }
                if !ink(x, y + 1) { add(x + 1, y + 1, x, y + 1) }
                if !ink(x - 1, y) { add(x, y + 1, x, y) }
            }
        }

        var loops: [[PlotPoint]] = []
        let starts = outgoing.keys.sorted()
        for start in starts {
            while let first = outgoing[start]?.popLast() {
                var corners = [start]
                var previous = start
                var current = first
                while current != start {
                    corners.append(current)
                    guard var choices = outgoing[current], !choices.isEmpty else { break }
                    var pick = choices.count - 1
                    if choices.count > 1 {
                        // Two areas touch at this corner. Turning right keeps each one
                        // its own loop instead of joining them through the corner.
                        let inX = current % stride - previous % stride
                        let inY = current / stride - previous / stride
                        let rightX = -inY
                        let rightY = inX
                        if let index = choices.firstIndex(where: {
                            $0 % stride - current % stride == rightX && $0 / stride - current / stride == rightY
                        }) {
                            pick = index
                        }
                    }
                    let next = choices.remove(at: pick)
                    outgoing[current] = choices
                    previous = current
                    current = next
                }
                guard current == start, corners.count >= 4 else { continue }
                if abs(signedArea(corners, stride: stride)) < options.speckleSizePx { continue }

                // The midpoints of the edges cut the pixel staircase's corners.
                var midpoints: [PlotPoint] = []
                midpoints.reserveCapacity(corners.count)
                for index in 0..<corners.count {
                    let a = corners[index]
                    let b = corners[(index + 1) % corners.count]
                    midpoints.append(PlotPoint(
                        x: Double(a % stride + b % stride) / 2,
                        y: Double(a / stride + b / stride) / 2
                    ))
                }
                var smooth = PolylineSimplifier.smooth(midpoints, closed: true)
                guard let head = smooth.first else { continue }
                smooth.append(head)
                let simplified = PolylineSimplifier.simplify(smooth, toleranceMm: options.tolerancePx)
                if simplified.count >= 4 { loops.append(simplified) }
            }
        }
        return loops
    }

    private static func signedArea(_ corners: [Int], stride: Int) -> Double {
        var twice = 0
        for index in 0..<corners.count {
            let a = corners[index]
            let b = corners[(index + 1) % corners.count]
            twice += (a % stride) * (b / stride) - (b % stride) * (a / stride)
        }
        return Double(twice) / 2
    }

    // MARK: - Centre line

    /// One-pixel-wide lines along the middle of every ink stroke, in pixel coordinates
    /// with Y down.
    static func centerlines(mask: [Bool], width: Int, height: Int, options: ImageTraceOptions) -> [[PlotPoint]] {
        let skeleton = thinned(mask: mask, width: width, height: height)
        func on(_ x: Int, _ y: Int) -> Bool {
            x >= 0 && y >= 0 && x < width && y < height && skeleton[y * width + x]
        }
        // Straight neighbours first, so a walk does not cut a corner diagonally and
        // strand the pixel in it.
        let steps = [(1, 0), (0, 1), (-1, 0), (0, -1), (1, 1), (-1, 1), (-1, -1), (1, -1)]
        func neighbours(_ index: Int) -> [Int] {
            let x = index % width
            let y = index / width
            return steps.compactMap { on(x + $0.0, y + $0.1) ? (y + $0.1) * width + (x + $0.0) : nil }
        }

        var visited = [Bool](repeating: false, count: skeleton.count)
        var paths: [[Int]] = []

        func walk(from start: Int) {
            var path = [start]
            visited[start] = true
            // A branch starts beside the line it leaves; begin on that line so the two join.
            if let joint = neighbours(start).first(where: { visited[$0] }) {
                path.insert(joint, at: 0)
            }
            var current = start
            while let next = neighbours(current).first(where: { !visited[$0] }) {
                visited[next] = true
                path.append(next)
                current = next
            }
            if path.count >= 3,
               let joint = neighbours(current).first(where: { visited[$0] && !path.suffix(3).contains($0) }) {
                path.append(joint)
            }
            paths.append(path)
        }

        // Line ends first, so open strokes are drawn end to end; whatever is left
        // afterwards is closed rings and the branches off them.
        for index in skeleton.indices where skeleton[index] && !visited[index] && neighbours(index).count == 1 {
            walk(from: index)
        }
        for index in skeleton.indices where skeleton[index] && !visited[index] {
            walk(from: index)
        }

        var result: [[PlotPoint]] = []
        for path in paths {
            guard Double(path.count) >= max(2, options.speckleSizePx) else { continue }
            let points = path.map { PlotPoint(x: Double($0 % width) + 0.5, y: Double($0 / width) + 0.5) }
            let closed = path.count > 3 && path.first == path.last
            var smooth = closed
                ? PolylineSimplifier.smooth(Array(points.dropLast()), closed: true)
                : PolylineSimplifier.smooth(points, closed: false)
            if closed, let head = smooth.first { smooth.append(head) }
            let simplified = PolylineSimplifier.simplify(smooth, toleranceMm: options.tolerancePx)
            if simplified.count >= 2 { result.append(simplified) }
        }
        return result
    }

    /// Zhang–Suen thinning: peels ink from the outside in until every stroke is one
    /// pixel wide.
    static func thinned(mask: [Bool], width: Int, height: Int) -> [Bool] {
        var grid = mask
        func at(_ x: Int, _ y: Int) -> Bool {
            x >= 0 && y >= 0 && x < width && y < height && grid[y * width + x]
        }
        var changed = true
        while changed {
            changed = false
            for pass in 0..<2 {
                var remove: [Int] = []
                for y in 0..<height {
                    for x in 0..<width where grid[y * width + x] {
                        // Neighbours clockwise from the one above.
                        let p = [
                            at(x, y - 1), at(x + 1, y - 1), at(x + 1, y), at(x + 1, y + 1),
                            at(x, y + 1), at(x - 1, y + 1), at(x - 1, y), at(x - 1, y - 1),
                        ]
                        var count = 0
                        var transitions = 0
                        for index in 0..<8 {
                            if p[index] { count += 1 }
                            if !p[index] && p[(index + 1) % 8] { transitions += 1 }
                        }
                        guard count >= 2, count <= 6, transitions == 1 else { continue }
                        let up = p[0], right = p[2], down = p[4], left = p[6]
                        if pass == 0 {
                            if !(up && right && down) && !(right && down && left) { remove.append(y * width + x) }
                        } else {
                            if !(up && right && left) && !(up && down && left) { remove.append(y * width + x) }
                        }
                    }
                }
                if !remove.isEmpty {
                    changed = true
                    for index in remove { grid[index] = false }
                }
            }
        }
        return grid
    }
}

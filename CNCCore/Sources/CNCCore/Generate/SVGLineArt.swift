import Foundation

/// Line art read from a generated SVG: pen strokes in the SVG's own units, Y down, each
/// tagged with the pen group it was drawn in.
///
/// This reads the subset of SVG that `GeneratePrompt` asks for, and is forgiving about
/// the rest: unknown elements are passed over, and a document cut off part-way gives
/// the shapes that were finished.
struct SVGLineArt {
    struct Stroke: Equatable {
        /// The number in the nearest enclosing `pen-N` group, or nil outside any.
        var pen: Int?
        var points: [PlotPoint]
    }

    var strokes: [Stroke] = []
    var viewBox: SVGToGCode.ViewBox?
    /// The closing `</svg>` was reached.
    var isClosed = false

    typealias Affine = SVGToGCode.Affine2D

    /// What a group passes down to the shapes inside it.
    private struct Frame {
        var name = ""
        var pen: Int?
        var transform = Affine.identity
        var fontSize: Double?
        var anchor: String?
        var dash: [Double] = []
        var hidden = false
    }

    private static let containers: Set<String> = ["svg", "g", "a", "switch"]
    /// Elements whose contents are definitions or text for a browser, not lines to draw.
    private static let skipped: Set<String> = [
        "defs", "style", "clippath", "mask", "pattern", "symbol", "marker", "metadata", "title",
        "desc", "script", "filter", "lineargradient", "radialgradient", "foreignobject",
    ]
    /// Drafting letters: the Hershey single-stroke sans.
    private static let font = StrokeFontLibrary.sans
    /// Capital height as a share of the SVG font size.
    static let capHeightPerFontSize = 0.7
    static let defaultFontSize = 3.0

    // MARK: - Reading

    static func read(_ svg: String) -> SVGLineArt {
        var art = SVGLineArt()
        let bytes = Array(svg.utf8)
        var stack = [Frame()]
        var sawRoot = false
        var index = 0

        scan: while let open = find(UInt8(ascii: "<"), in: bytes, from: index) {
            if starts(bytes, at: open, with: "<!--") {
                guard let end = find("-->", in: bytes, from: open + 4) else { break }
                index = end + 3
                continue
            }
            guard open + 1 < bytes.count else { break }
            if bytes[open + 1] == UInt8(ascii: "!") || bytes[open + 1] == UInt8(ascii: "?") {
                guard let end = find(UInt8(ascii: ">"), in: bytes, from: open) else { break }
                index = end + 1
                continue
            }
            // A tag with no end is where a cut-off reply stops.
            guard let close = tagEnd(in: bytes, from: open + 1) else { break }
            var raw = string(bytes, open + 1, close)
            index = close + 1

            if raw.hasPrefix("/") {
                let name = elementName(String(raw.dropFirst()))
                if let depth = stack.lastIndex(where: { $0.name == name }), depth > 0 {
                    stack.removeSubrange(depth...)
                    if name == "svg", stack.count == 1 { art.isClosed = true }
                }
                continue
            }

            let selfClosing = raw.hasSuffix("/")
            if selfClosing { raw.removeLast() }
            let name = elementName(raw)
            let attributes = self.attributes(String(raw.dropFirst(rawNameLength(raw))))
            let top = stack[stack.count - 1]

            if skipped.contains(name) {
                if selfClosing { continue }
                guard let end = closingTag(named: name, in: bytes, from: index) else { break scan }
                index = end
                continue
            }

            if containers.contains(name) {
                if name == "svg", !sawRoot {
                    sawRoot = true
                    art.viewBox = viewBox(attributes)
                }
                var frame = top
                frame.name = name
                frame.pen = pen(attributes) ?? top.pen
                frame.transform = top.transform.concatenating(transform(attributes["transform"]))
                frame.fontSize = number(attributes["font-size"]) ?? top.fontSize
                frame.anchor = attributes["text-anchor"] ?? top.anchor
                frame.dash = dashPattern(attributes["stroke-dasharray"]) ?? top.dash
                frame.hidden = top.hidden || isHidden(attributes)
                if !selfClosing { stack.append(frame) }
                continue
            }

            if name == "text" {
                if selfClosing { continue }
                guard let end = closingTag(named: "text", in: bytes, from: index),
                      let innerEnd = findBackwards(UInt8(ascii: "<"), in: bytes, before: end) else { break scan }
                let inner = string(bytes, index, innerEnd)
                index = end
                if top.hidden || isHidden(attributes) { continue }
                let placed = top.transform.concatenating(transform(attributes["transform"]))
                let pen = pen(attributes) ?? top.pen
                for stroke in textStrokes(inner, attributes, top) {
                    art.strokes.append(Stroke(pen: pen, points: stroke.map(placed.apply)))
                }
                continue
            }

            guard let local = shape(name, attributes, viewBox: art.viewBox) else { continue }
            if top.hidden || isHidden(attributes) { continue }
            let placed = top.transform.concatenating(transform(attributes["transform"]))
            let dash = dashPattern(attributes["stroke-dasharray"]) ?? top.dash
            let pen = pen(attributes) ?? top.pen
            for polyline in local {
                let points = polyline.map(placed.apply)
                let pieces = dash.isEmpty ? [points] : dashed(points, pattern: dash)
                for piece in pieces {
                    art.strokes.append(Stroke(pen: pen, points: piece))
                }
            }
        }
        return art
    }

    // MARK: - Shapes

    /// The element's lines in its own coordinates, or nil when it is not a shape the pen
    /// can draw.
    private static func shape(
        _ name: String,
        _ attributes: [String: String],
        viewBox: SVGToGCode.ViewBox?
    ) -> [[PlotPoint]]? {
        /// A missing attribute takes the SVG default; one that is not a number spoils the shape.
        func value(_ key: String, default fallback: Double? = 0) -> Double? {
            guard let raw = attributes[key] else { return fallback }
            return number(raw)
        }
        switch name {
        case "path":
            guard let d = attributes["d"] else { return nil }
            return polylines(SVGToGCode.parsePathD(d))
        case "line":
            guard let x1 = value("x1"), let y1 = value("y1"), let x2 = value("x2"), let y2 = value("y2") else {
                return nil
            }
            return [[PlotPoint(x: x1, y: y1), PlotPoint(x: x2, y: y2)]]
        case "polyline", "polygon":
            let numbers = self.numbers(attributes["points"] ?? "")
            guard numbers.count >= 4 else { return nil }
            var points = stride(from: 0, to: numbers.count - 1, by: 2).map {
                PlotPoint(x: numbers[$0], y: numbers[$0 + 1])
            }
            if name == "polygon", let first = points.first { points.append(first) }
            return [points]
        case "rect":
            guard let x = value("x"), let y = value("y"),
                  let width = value("width", default: nil), let height = value("height", default: nil),
                  width > 0, height > 0 else { return nil }
            if isBackground(x: x, y: y, width: width, height: height, attributes, viewBox) { return nil }
            let corners = [
                PlotPoint(x: x, y: y), PlotPoint(x: x + width, y: y),
                PlotPoint(x: x + width, y: y + height), PlotPoint(x: x, y: y + height),
            ]
            return [corners + [corners[0]]]
        case "circle":
            guard let cx = value("cx"), let cy = value("cy"), let r = value("r", default: nil), r > 0 else {
                return nil
            }
            return [ellipse(cx: cx, cy: cy, rx: r, ry: r)]
        case "ellipse":
            guard let cx = value("cx"), let cy = value("cy"),
                  let rx = value("rx", default: nil), let ry = value("ry", default: nil),
                  rx > 0, ry > 0 else { return nil }
            return [ellipse(cx: cx, cy: cy, rx: rx, ry: ry)]
        default:
            return nil
        }
    }

    /// A filled rect over the whole drawing is a background colour, which a pen would
    /// draw as a frame around the sheet.
    private static func isBackground(
        x: Double, y: Double, width: Double, height: Double,
        _ attributes: [String: String],
        _ viewBox: SVGToGCode.ViewBox?
    ) -> Bool {
        guard let viewBox, viewBox.width > 0, viewBox.height > 0,
              let fill = attributes["fill"]?.lowercased(), fill != "none", fill != "transparent" else {
            return false
        }
        return width >= viewBox.width * 0.98 && height >= viewBox.height * 0.98
    }

    /// Enough segments that the curve strays less than 0.02 units from a true ellipse.
    private static func ellipse(cx: Double, cy: Double, rx: Double, ry: Double) -> [PlotPoint] {
        let radius = max(rx, ry)
        let step = acos(max(0, 1 - 0.02 / radius))
        let segments = min(360, max(12, Int((Double.pi / max(step, 0.001)).rounded(.up))))
        return (0...segments).map { index in
            let angle = Double(index % segments) / Double(segments) * 2 * Double.pi
            return PlotPoint(x: cx + rx * cos(angle), y: cy + ry * sin(angle))
        }
    }

    static func polylines(_ commands: [PlotCommand]) -> [[PlotPoint]] {
        var result: [[PlotPoint]] = []
        var current: [PlotPoint] = []
        for command in commands {
            switch command {
            case .move(let point):
                if current.count > 1 { result.append(current) }
                current = [PlotPoint(x: point.x, y: point.y)]
            case .line(let point):
                current.append(PlotPoint(x: point.x, y: point.y))
            case .penChange:
                break
            }
        }
        if current.count > 1 { result.append(current) }
        return result
    }

    // MARK: - Dashes

    /// A dash pattern as on-off lengths, `[]` for a solid line, or nil when the element
    /// says nothing and its group decides. A pattern finer than a pen can show is solid.
    private static func dashPattern(_ raw: String?) -> [Double]? {
        guard let raw else { return nil }
        var pattern = numbers(raw)
        guard !pattern.isEmpty, !pattern.contains(where: { $0 < 0 }) else { return [] }
        if pattern.count % 2 == 1 { pattern += pattern }
        return pattern.reduce(0, +) < 0.5 ? [] : pattern
    }

    static func dashed(_ points: [PlotPoint], pattern: [Double]) -> [[PlotPoint]] {
        guard points.count > 1, pattern.count > 1, pattern.reduce(0, +) > 0 else { return [points] }
        var result: [[PlotPoint]] = []
        var entry = 0
        var remaining = pattern[0]
        var drawing = true
        var current = [points[0]]
        for next in 1..<points.count {
            var from = points[next - 1]
            let to = points[next]
            var length = hypot(to.x - from.x, to.y - from.y)
            while length > remaining + 1e-9 {
                let share = remaining / length
                let cut = PlotPoint(x: from.x + (to.x - from.x) * share, y: from.y + (to.y - from.y) * share)
                if drawing {
                    current.append(cut)
                    result.append(current)
                    current = []
                } else {
                    current = [cut]
                }
                drawing.toggle()
                length -= remaining
                entry = (entry + 1) % pattern.count
                remaining = pattern[entry]
                from = cut
            }
            remaining -= length
            if drawing { current.append(to) }
        }
        if drawing, current.count > 1 { result.append(current) }
        return result
    }

    // MARK: - Text

    /// The strokes of a `<text>` element in SVG units, before its transform.
    private static func textStrokes(_ inner: String, _ attributes: [String: String], _ frame: Frame) -> [[PlotPoint]] {
        let fontSize = max(number(attributes["font-size"]) ?? frame.fontSize ?? defaultFontSize, 0.1)
        let anchor = (attributes["text-anchor"] ?? frame.anchor ?? "start").lowercased()
        func first(_ key: String, in source: [String: String]) -> Double? {
            guard let raw = source[key] else { return nil }
            let scale = raw.lowercased().contains("em") ? fontSize : 1
            return numbers(raw).first.map { $0 * scale }
        }

        struct Line { var x: Double; var y: Double; var text = "" }
        var lines = [Line(
            x: (first("x", in: attributes) ?? 0) + (first("dx", in: attributes) ?? 0),
            y: (first("y", in: attributes) ?? 0) + (first("dy", in: attributes) ?? 0)
        )]

        // Plain text joins the line being written; a span that names a place starts another.
        var rest = Substring(inner)
        while let open = rest.firstIndex(of: "<") {
            lines[lines.count - 1].text += rest[..<open]
            guard let close = rest[open...].firstIndex(of: ">") else { rest = ""; break }
            let tag = String(rest[rest.index(after: open)..<close])
            rest = rest[rest.index(after: close)...]
            guard !tag.hasPrefix("/"), elementName(tag) == "tspan" else { continue }
            let span = self.attributes(String(tag.dropFirst(rawNameLength(tag))))
            let dy = first("dy", in: span) ?? 0
            guard span["x"] != nil || span["y"] != nil || dy != 0 else { continue }
            let current = lines[lines.count - 1]
            lines.append(Line(
                x: (first("x", in: span) ?? current.x) + (first("dx", in: span) ?? 0),
                y: (first("y", in: span) ?? current.y) + dy
            ))
        }
        lines[lines.count - 1].text += rest

        let height = fontSize * capHeightPerFontSize
        let spacing = font.naturalLetterSpacingEm
        var strokes: [[PlotPoint]] = []
        for line in lines {
            let text = plain(line.text)
            guard !text.isEmpty else { continue }
            let width = SingleLineText.measureWidthMm(text, heightMm: height, letterSpacing: spacing, font: font)
            let shift: Double
            switch anchor {
            case "middle": shift = width / 2
            case "end": shift = width
            default: shift = 0
            }
            let job = SingleLineText.plotJob(
                text: text, heightMm: height, origin: PlotPoint(x: 0, y: 0), letterSpacing: spacing, font: font
            )
            // The letters are drawn Y up from their baseline; the SVG counts Y down.
            for stroke in polylines(job.commands) {
                strokes.append(stroke.map { PlotPoint(x: line.x + $0.x - shift, y: line.y - $0.y) })
            }
        }
        return strokes
    }

    /// Text as the pen will write it: entities decoded, runs of space made one, and the
    /// few typographic characters the drafting letters lack swapped for plain ones.
    static func plain(_ raw: String) -> String {
        var text = raw
        if text.contains("&") {
            let named = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&apos;": "'", "&nbsp;": " "]
            var decoded = ""
            var rest = Substring(text)
            while let amp = rest.firstIndex(of: "&") {
                decoded += rest[..<amp]
                let tail = rest[amp...]
                if let semi = tail.firstIndex(of: ";"), tail.distance(from: amp, to: semi) <= 8 {
                    let entity = String(tail[...semi])
                    let body = entity.dropFirst().dropLast()
                    if let known = named[entity] {
                        decoded += known
                    } else if body.hasPrefix("#x") || body.hasPrefix("#X"),
                              let code = UInt32(body.dropFirst(2), radix: 16), let scalar = Unicode.Scalar(code) {
                        decoded.unicodeScalars.append(scalar)
                    } else if body.hasPrefix("#"), let code = UInt32(body.dropFirst()), let scalar = Unicode.Scalar(code) {
                        decoded.unicodeScalars.append(scalar)
                    } else {
                        decoded += entity
                    }
                    rest = tail[tail.index(after: semi)...]
                } else {
                    decoded += "&"
                    rest = tail.dropFirst()
                }
            }
            text = decoded + rest
        }
        let swaps: [Character: String] = [
            "×": "x", "–": "-", "—": "-", "−": "-", "‘": "'", "’": "'", "“": "\"", "”": "\"", "…": "...",
        ]
        text = String(text.flatMap { swaps[$0] ?? String($0) })
        return text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    // MARK: - Attributes

    private static let attributePattern = try? NSRegularExpression(
        pattern: #"([A-Za-z_:][-A-Za-z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)')"#
    )

    /// The tag's attributes by lowercased name, with `style` declarations folded in.
    static func attributes(_ text: String) -> [String: String] {
        guard let pattern = attributePattern else { return [:] }
        var result: [String: String] = [:]
        let range = NSRange(text.startIndex..., in: text)
        for match in pattern.matches(in: text, options: [], range: range) {
            guard let nameRange = Range(match.range(at: 1), in: text) else { continue }
            let valueRange = Range(match.range(at: 2), in: text) ?? Range(match.range(at: 3), in: text)
            result[text[nameRange].lowercased()] = valueRange.map { String(text[$0]) } ?? ""
        }
        if let style = result["style"] {
            for declaration in style.split(separator: ";") {
                let parts = declaration.split(separator: ":", maxSplits: 1)
                guard parts.count == 2 else { continue }
                let key = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
                result[key] = parts[1].trimmingCharacters(in: .whitespaces)
            }
        }
        return result
    }

    private static func isHidden(_ attributes: [String: String]) -> Bool {
        attributes["display"]?.lowercased() == "none" || attributes["visibility"]?.lowercased() == "hidden"
    }

    /// The N of a `pen-N` in the element's id or class, or of `data-pen="N"`.
    private static func pen(_ attributes: [String: String]) -> Int? {
        if let direct = attributes["data-pen"].flatMap({ Int($0.trimmingCharacters(in: .whitespaces)) }) {
            return direct
        }
        let names = [attributes["id"], attributes["class"]].compactMap { $0 }.joined(separator: " ")
        for word in names.lowercased().split(whereSeparator: { $0.isWhitespace }) where word.hasPrefix("pen") {
            let digits = word.dropFirst(3).drop(while: { $0 == "-" || $0 == "_" })
            if !digits.isEmpty, let value = Int(digits) { return value }
        }
        return nil
    }

    private static func viewBox(_ attributes: [String: String]) -> SVGToGCode.ViewBox? {
        if let raw = attributes["viewbox"] {
            let parts = numbers(raw)
            if parts.count == 4, parts[2] > 0, parts[3] > 0 {
                return SVGToGCode.ViewBox(minX: parts[0], minY: parts[1], width: parts[2], height: parts[3])
            }
        }
        if let width = number(attributes["width"]), let height = number(attributes["height"]), width > 0, height > 0 {
            return SVGToGCode.ViewBox(minX: 0, minY: 0, width: width, height: height)
        }
        return nil
    }

    private static let transformPattern = try? NSRegularExpression(pattern: #"([A-Za-z]+)\s*\(([^)]*)\)"#)

    /// An SVG transform list as one matrix. The list's last entry acts on the shape first.
    static func transform(_ raw: String?) -> Affine {
        guard let raw, let pattern = transformPattern else { return .identity }
        var result = Affine.identity
        for match in pattern.matches(in: raw, options: [], range: NSRange(raw.startIndex..., in: raw)) {
            guard let nameRange = Range(match.range(at: 1), in: raw),
                  let argumentRange = Range(match.range(at: 2), in: raw) else { continue }
            let values = numbers(String(raw[argumentRange]))
            let next: Affine
            switch raw[nameRange].lowercased() {
            case "translate" where !values.isEmpty:
                next = .translate(tx: values[0], ty: values.count > 1 ? values[1] : 0)
            case "scale" where !values.isEmpty:
                next = .scale(sx: values[0], sy: values.count > 1 ? values[1] : values[0])
            case "rotate" where !values.isEmpty:
                let angle = values[0] * Double.pi / 180
                let turn = Affine(a: cos(angle), b: sin(angle), c: -sin(angle), d: cos(angle), e: 0, f: 0)
                if values.count >= 3 {
                    next = Affine.translate(tx: values[1], ty: values[2])
                        .concatenating(turn)
                        .concatenating(.translate(tx: -values[1], ty: -values[2]))
                } else {
                    next = turn
                }
            case "matrix" where values.count >= 6:
                next = Affine(a: values[0], b: values[1], c: values[2], d: values[3], e: values[4], f: values[5])
            case "skewx" where !values.isEmpty:
                next = Affine(a: 1, b: 0, c: tan(values[0] * Double.pi / 180), d: 1, e: 0, f: 0)
            case "skewy" where !values.isEmpty:
                next = Affine(a: 1, b: tan(values[0] * Double.pi / 180), c: 0, d: 1, e: 0, f: 0)
            default:
                continue
            }
            result = result.concatenating(next)
        }
        return result
    }

    // MARK: - Numbers

    /// The number a value starts with, whatever unit follows it. Nil for a percentage or
    /// anything that is not a number.
    static func number(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.hasSuffix("%"), let (value, _) = leadingNumber(Substring(text)) else { return nil }
        return value
    }

    /// Every number in a list separated by spaces or commas.
    static func numbers(_ raw: String) -> [Double] {
        var result: [Double] = []
        var rest = Substring(raw)
        while !rest.isEmpty {
            if let (value, after) = leadingNumber(rest) {
                result.append(value)
                rest = after
            } else {
                rest = rest.dropFirst()
            }
        }
        return result
    }

    /// A finite number at the start of the text, and what follows it.
    private static func leadingNumber(_ text: Substring) -> (Double, Substring)? {
        var index = text.startIndex
        func peek() -> Character? { index < text.endIndex ? text[index] : nil }
        if let sign = peek(), sign == "-" || sign == "+" { index = text.index(after: index) }
        var digits = 0
        while let character = peek(), character.isASCII, character.isNumber {
            digits += 1
            index = text.index(after: index)
        }
        if peek() == "." {
            let dot = index
            index = text.index(after: index)
            var decimals = 0
            while let character = peek(), character.isASCII, character.isNumber {
                decimals += 1
                index = text.index(after: index)
            }
            digits += decimals
            if decimals == 0 { index = digits > 0 ? index : dot }
        }
        guard digits > 0 else { return nil }
        // An exponent only when digits follow it, so "1em" is 1 and "1e3" is 1000.
        if let e = peek(), e == "e" || e == "E" {
            var probe = text.index(after: index)
            if probe < text.endIndex, text[probe] == "-" || text[probe] == "+" { probe = text.index(after: probe) }
            if probe < text.endIndex, text[probe].isASCII, text[probe].isNumber {
                while probe < text.endIndex, text[probe].isASCII, text[probe].isNumber {
                    probe = text.index(after: probe)
                }
                index = probe
            }
        }
        guard let value = Double(text[text.startIndex..<index]), value.isFinite else { return nil }
        return (value, text[index...])
    }

    // MARK: - Scanning

    private static func string(_ bytes: [UInt8], _ from: Int, _ to: Int) -> String {
        String(decoding: bytes[from..<max(from, to)], as: UTF8.self)
    }

    private static func find(_ byte: UInt8, in bytes: [UInt8], from: Int) -> Int? {
        var index = from
        while index < bytes.count {
            if bytes[index] == byte { return index }
            index += 1
        }
        return nil
    }

    private static func findBackwards(_ byte: UInt8, in bytes: [UInt8], before: Int) -> Int? {
        var index = min(before, bytes.count) - 1
        while index >= 0 {
            if bytes[index] == byte { return index }
            index -= 1
        }
        return nil
    }

    private static func find(_ text: String, in bytes: [UInt8], from: Int, anyCase: Bool = false) -> Int? {
        let needle = Array(text.utf8)
        guard !needle.isEmpty, bytes.count >= needle.count else { return nil }
        var index = max(from, 0)
        while index + needle.count <= bytes.count {
            var matched = true
            for offset in 0..<needle.count {
                var byte = bytes[index + offset]
                if anyCase, byte >= 65, byte <= 90 { byte += 32 }
                if byte != needle[offset] {
                    matched = false
                    break
                }
            }
            if matched { return index }
            index += 1
        }
        return nil
    }

    private static func starts(_ bytes: [UInt8], at index: Int, with text: String) -> Bool {
        let needle = Array(text.utf8)
        return index + needle.count <= bytes.count && Array(bytes[index..<index + needle.count]) == needle
    }

    /// The `>` that ends a tag, passing over any inside a quoted attribute.
    private static func tagEnd(in bytes: [UInt8], from: Int) -> Int? {
        var quote: UInt8?
        var index = from
        while index < bytes.count {
            let byte = bytes[index]
            if let open = quote {
                if byte == open { quote = nil }
            } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                quote = byte
            } else if byte == UInt8(ascii: ">") {
                return index
            }
            index += 1
        }
        return nil
    }

    /// The index just past `</name>`, or nil when the document ends before it.
    private static func closingTag(named name: String, in bytes: [UInt8], from: Int) -> Int? {
        guard let start = find("</" + name, in: bytes, from: from, anyCase: true),
              let end = find(UInt8(ascii: ">"), in: bytes, from: start) else { return nil }
        return end + 1
    }

    private static func rawNameLength(_ tag: String) -> Int {
        tag.prefix(while: { !$0.isWhitespace && $0 != "/" }).count
    }

    /// The element's name in lower case, without a namespace prefix.
    private static func elementName(_ tag: String) -> String {
        let name = tag.trimmingCharacters(in: .whitespaces).prefix(while: { !$0.isWhitespace && $0 != "/" })
        return (name.split(separator: ":").last.map(String.init) ?? String(name)).lowercased()
    }
}

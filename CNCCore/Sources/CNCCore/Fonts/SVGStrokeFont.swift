import Foundation

/// Reads a single-line SVG font: an SVG 1.1 `<font>` whose glyphs are open pen paths
/// rather than filled outlines.
///
/// Glyph paths in an SVG font have y growing upward from the baseline, which is how
/// `StrokeFont` wants them, so nothing is flipped.
enum SVGStrokeFont {
    struct Parsed {
        var family: String
        var unitsPerEm: Double
        /// Glyphs in the font's own units.
        var glyphs: [Character: StrokeFont.Glyph]
        var spaceAdvance: Double?
        /// Glyphs whose path this reader could not follow. They are left out.
        var unreadable: [Character]
    }

    /// How many straight pieces stand in for one curve. The handwriting fonts use curves
    /// only for a few accents, which are small.
    private static let curveSteps = 8

    static func parse(_ text: String) -> Parsed? {
        let bytes = Array(text.utf8)
        guard let font = tag("<font", in: bytes, from: 0) else { return nil }
        let fontAttributes = attributes(in: bytes, font.body)
        let defaultAdvance = number(fontAttributes["horiz-adv-x"]) ?? 500

        var family = ""
        var unitsPerEm = 1000.0
        if let face = tag("<font-face", in: bytes, from: 0) {
            let faceAttributes = attributes(in: bytes, face.body)
            family = faceAttributes["font-family"] ?? ""
            unitsPerEm = number(faceAttributes["units-per-em"]) ?? 1000
        }

        var parsed = Parsed(family: family, unitsPerEm: unitsPerEm, glyphs: [:], spaceAdvance: nil, unreadable: [])
        var cursor = 0
        while let glyph = tag("<glyph", in: bytes, from: cursor) {
            cursor = glyph.end
            let values = attributes(in: bytes, glyph.body)
            guard let character = character(values["unicode"]) else { continue }
            let advance = number(values["horiz-adv-x"]) ?? defaultAdvance
            if character == " " || character == "\u{A0}" {
                if character == " " { parsed.spaceAdvance = advance }
                continue
            }
            guard let path = values["d"], !path.isEmpty else { continue }
            guard let strokes = strokes(Array(path.utf8)) else {
                parsed.unreadable.append(character)
                continue
            }
            guard !strokes.isEmpty else { continue }
            parsed.glyphs[character] = StrokeFont.Glyph(advance: advance, strokes: strokes)
        }
        return parsed.glyphs.isEmpty ? nil : parsed
    }

    /// Scales a parsed font so that a capital letter is 1.0 tall, and measures how far
    /// its letters reach above and below the line.
    static func letters(_ parsed: Parsed) -> StrokeFont.Letters {
        func top(_ character: Character) -> Double? {
            parsed.glyphs[character]?.strokes.flatMap { $0.map(\.y) }.max()
        }
        func bottom(_ character: Character) -> Double? {
            parsed.glyphs[character]?.strokes.flatMap { $0.map(\.y) }.min()
        }
        // Handwritten capitals differ in height and some carry a flourish, so the
        // capital height is the middle one, not the tallest.
        let capitals = "ABCDEFGHIJKLMNOPQRSTUVWXYZ".compactMap(top).sorted()
        let capHeight = capitals.isEmpty ? parsed.unitsPerEm * 0.7 : capitals[capitals.count / 2]
        guard capHeight > 0 else { return .none }
        let scale = 1 / capHeight

        var glyphs: [Character: StrokeFont.Glyph] = [:]
        glyphs.reserveCapacity(parsed.glyphs.count)
        for (character, glyph) in parsed.glyphs {
            glyphs[character] = StrokeFont.Glyph(
                advance: glyph.advance * scale,
                strokes: glyph.strokes.map { $0.map { PlotPoint(x: $0.x * scale, y: $0.y * scale) } }
            )
        }
        // Room is kept for the letters and digits. An accent on a capital may rise a
        // little above it, as it does in print.
        let measured = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789"
        let ascent = measured.compactMap(top).max().map { $0 * scale } ?? 1
        let descent = measured.compactMap(bottom).min().map { -$0 * scale } ?? 0
        return StrokeFont.Letters(
            glyphs: glyphs,
            spaceAdvance: (parsed.spaceAdvance ?? parsed.unitsPerEm * 0.3) * scale,
            ascentEm: max(ascent, 1),
            descentEm: max(descent, 0)
        )
    }

    // MARK: - Tags and attributes

    /// The next tag that starts with `name`, as the range of its attributes and where it ends.
    private static func tag(_ name: String, in bytes: [UInt8], from start: Int) -> (body: Range<Int>, end: Int)? {
        let needle = Array(name.utf8)
        var index = start
        let last = bytes.count - needle.count
        while index <= last {
            if bytes[index] == needle[0], matches(needle, in: bytes, at: index) {
                let after = index + needle.count
                // "<font" must not match "<font-face", nor "<glyph" some longer name.
                if after < bytes.count, isSpace(bytes[after]) {
                    var close = after
                    while close < bytes.count, bytes[close] != UInt8(ascii: ">") { close += 1 }
                    return (after..<close, min(close + 1, bytes.count))
                }
            }
            index += 1
        }
        return nil
    }

    private static func matches(_ needle: [UInt8], in bytes: [UInt8], at index: Int) -> Bool {
        for offset in 0..<needle.count where bytes[index + offset] != needle[offset] {
            return false
        }
        return true
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09
    }

    private static func attributes(in bytes: [UInt8], _ range: Range<Int>) -> [String: String] {
        var found: [String: String] = [:]
        var index = range.lowerBound
        let end = range.upperBound
        while index < end {
            while index < end, isSpace(bytes[index]) || bytes[index] == UInt8(ascii: "/") { index += 1 }
            let nameStart = index
            while index < end, bytes[index] != UInt8(ascii: "="), !isSpace(bytes[index]) { index += 1 }
            let name = String(decoding: bytes[nameStart..<index], as: UTF8.self)
            while index < end, isSpace(bytes[index]) { index += 1 }
            guard index < end, bytes[index] == UInt8(ascii: "=") else { continue }
            index += 1
            while index < end, isSpace(bytes[index]) { index += 1 }
            guard index < end, bytes[index] == UInt8(ascii: "\"") || bytes[index] == UInt8(ascii: "'") else { continue }
            let quote = bytes[index]
            index += 1
            let valueStart = index
            while index < end, bytes[index] != quote { index += 1 }
            if !name.isEmpty {
                found[name] = String(decoding: bytes[valueStart..<index], as: UTF8.self)
            }
            index += 1
        }
        return found
    }

    private static func number(_ text: String?) -> Double? {
        guard let text else { return nil }
        return Double(text.trimmingCharacters(in: .whitespaces))
    }

    /// The one character a glyph's `unicode` attribute names. Ligatures are left out.
    private static func character(_ value: String?) -> Character? {
        guard let value, !value.isEmpty else { return nil }
        var decoded = value
        if value.contains("&") {
            decoded = ""
            var rest = Substring(value)
            while let amp = rest.firstIndex(of: "&") {
                decoded += rest[rest.startIndex..<amp]
                guard let semi = rest[amp...].firstIndex(of: ";") else { return nil }
                let entity = rest[rest.index(after: amp)..<semi]
                switch entity {
                case "amp": decoded += "&"
                case "lt": decoded += "<"
                case "gt": decoded += ">"
                case "quot": decoded += "\""
                case "apos": decoded += "'"
                default:
                    guard entity.hasPrefix("#") else { return nil }
                    let digits = entity.dropFirst()
                    let code = digits.hasPrefix("x") || digits.hasPrefix("X")
                        ? UInt32(digits.dropFirst(), radix: 16)
                        : UInt32(digits, radix: 10)
                    guard let code, let scalar = Unicode.Scalar(code) else { return nil }
                    decoded.unicodeScalars.append(scalar)
                }
                rest = rest[rest.index(after: semi)...]
            }
            decoded += rest
        }
        guard decoded.count == 1, decoded.unicodeScalars.count == 1 else { return nil }
        return decoded.first
    }

    // MARK: - Path data

    /// The pen strokes of an SVG path made of moves, lines and cubic curves. Nil when the
    /// path uses anything else, so a glyph is never drawn wrongly.
    private static func strokes(_ bytes: [UInt8]) -> [[PlotPoint]]? {
        var strokes: [[PlotPoint]] = []
        var current: [PlotPoint] = []
        var position = PlotPoint(x: 0, y: 0)
        var start = position
        var command: UInt8 = 0
        var index = 0

        func skipSeparators() {
            while index < bytes.count, isSpace(bytes[index]) || bytes[index] == UInt8(ascii: ",") { index += 1 }
        }
        func nextNumber() -> Double? {
            skipSeparators()
            let begin = index
            if index < bytes.count, bytes[index] == UInt8(ascii: "-") || bytes[index] == UInt8(ascii: "+") { index += 1 }
            var digits = 0
            while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 { index += 1; digits += 1 }
            if index < bytes.count, bytes[index] == UInt8(ascii: ".") {
                index += 1
                while index < bytes.count, bytes[index] >= 0x30, bytes[index] <= 0x39 { index += 1; digits += 1 }
            }
            guard digits > 0 else { index = begin; return nil }
            if index < bytes.count, bytes[index] == UInt8(ascii: "e") || bytes[index] == UInt8(ascii: "E") {
                var exponent = index + 1
                if exponent < bytes.count, bytes[exponent] == UInt8(ascii: "-") || bytes[exponent] == UInt8(ascii: "+") {
                    exponent += 1
                }
                let exponentDigits = exponent
                while exponent < bytes.count, bytes[exponent] >= 0x30, bytes[exponent] <= 0x39 { exponent += 1 }
                if exponent > exponentDigits { index = exponent }
            }
            return Double(String(decoding: bytes[begin..<index], as: UTF8.self))
        }
        func point(relative: Bool) -> PlotPoint? {
            guard let x = nextNumber(), let y = nextNumber() else { return nil }
            return relative ? PlotPoint(x: position.x + x, y: position.y + y) : PlotPoint(x: x, y: y)
        }
        func finishStroke() {
            if current.count > 1 { strokes.append(current) }
            current = []
        }

        while true {
            skipSeparators()
            guard index < bytes.count else { break }
            let byte = bytes[index]
            if (byte >= 0x41 && byte <= 0x5A) || (byte >= 0x61 && byte <= 0x7A) {
                command = byte
                index += 1
                if command == UInt8(ascii: "Z") || command == UInt8(ascii: "z") {
                    if !current.isEmpty { current.append(start) }
                    position = start
                    finishStroke()
                    continue
                }
            }
            let relative = command >= 0x61
            switch command {
            case UInt8(ascii: "M"), UInt8(ascii: "m"):
                guard let target = point(relative: relative) else { return nil }
                finishStroke()
                position = target
                start = target
                current = [target]
                // Coordinates after the first pair of a move are lines.
                command = relative ? UInt8(ascii: "l") : UInt8(ascii: "L")
            case UInt8(ascii: "L"), UInt8(ascii: "l"):
                guard let target = point(relative: relative) else { return nil }
                if current.isEmpty { current = [position] }
                current.append(target)
                position = target
            case UInt8(ascii: "C"), UInt8(ascii: "c"):
                guard let first = point(relative: relative),
                      let second = point(relative: relative),
                      let target = point(relative: relative) else { return nil }
                if current.isEmpty { current = [position] }
                let from = position
                for step in 1...curveSteps {
                    let t = Double(step) / Double(curveSteps)
                    let u = 1 - t
                    current.append(PlotPoint(
                        x: u * u * u * from.x + 3 * u * u * t * first.x + 3 * u * t * t * second.x + t * t * t * target.x,
                        y: u * u * u * from.y + 3 * u * u * t * first.y + 3 * u * t * t * second.y + t * t * t * target.y
                    ))
                }
                position = target
            default:
                return nil
            }
        }
        finishStroke()
        return strokes
    }
}

import Foundation

/// Exchanges the X and Y axes between Penlift and a plotter whose motors are the other way
/// round.
///
/// On the Bachin 3C TA4 the long left–right rail is the plotter's Y axis and the short
/// front–back arm is its X axis. No controller setting can exchange two axes, so without
/// this every drawing would come out mirrored. Penlift keeps working in its own bed axes,
/// with X along the long rail, and every line on its way to the plotter and every line
/// coming back passes through `exchange`. It swaps the two axes in G-code words, jogs,
/// settings, direction masks, positions and switch reports. Swapping is its own inverse,
/// so the same function serves both directions.
///
/// A swap is a mirror image, so arcs turn the other way (`G2` ↔ `G3`) and exchange their
/// `I` and `J` offsets.
public enum AxisSwap {
    /// The line with X and Y exchanged. Lines that name no axis come back unchanged.
    public static func exchange(_ line: String) -> String {
        if line.hasSuffix("\n") {
            return exchange(String(line.dropLast())) + "\n"
        }
        if line.hasSuffix("\r") {
            return exchange(String(line.dropLast())) + "\r"
        }
        if line.hasPrefix("<"), line.hasSuffix(">") {
            return statusReport(line)
        }
        if line.hasPrefix("[") {
            return coordinateReport(line)
        }
        if line.hasPrefix("$") {
            return systemLine(line)
        }
        return gcode(line) ?? line
    }

    // MARK: G-code

    /// Swaps axis words in a line of G-code, leaving comments alone. Nil when the line is
    /// not G-code (`ok`, `error:3`, the banner), so it is passed on untouched.
    static func gcode(_ line: String) -> String? {
        var out = ""
        var index = line.startIndex
        var sawWord = false
        while index < line.endIndex {
            let ch = line[index]
            if ch == "(" {
                let end = line[index...].firstIndex(of: ")").map { line.index(after: $0) } ?? line.endIndex
                out += line[index..<end]
                index = end
                continue
            }
            if ch == ";" {
                out += line[index...]
                break
            }
            if ch == " " || ch == "\t" {
                out.append(ch)
                index = line.index(after: index)
                continue
            }
            guard ch.isASCII, ch.isLetter else { return nil }
            var numberStart = line.index(after: index)
            var spaces = ""
            while numberStart < line.endIndex, line[numberStart] == " " {
                spaces.append(" ")
                numberStart = line.index(after: numberStart)
            }
            var numberEnd = numberStart
            while numberEnd < line.endIndex, line[numberEnd].isNumber || "+-.".contains(line[numberEnd]) {
                numberEnd = line.index(after: numberEnd)
            }
            let number = String(line[numberStart..<numberEnd])
            guard let value = Double(number) else { return nil }
            sawWord = true
            let upper = Character(ch.uppercased())
            var letter = ch
            var text = number
            switch upper {
            case "X": letter = swappedCase("Y", like: ch)
            case "Y": letter = swappedCase("X", like: ch)
            case "I": letter = swappedCase("J", like: ch)
            case "J": letter = swappedCase("I", like: ch)
            case "G" where value == 2: text = number.replacingOccurrences(of: "2", with: "3")
            case "G" where value == 3: text = number.replacingOccurrences(of: "3", with: "2")
            default: break
            }
            out.append(letter)
            out += spaces
            out += text
            index = numberEnd
        }
        return sawWord ? out : nil
    }

    private static func swappedCase(_ upper: Character, like original: Character) -> Character {
        original.isLowercase ? Character(upper.lowercased()) : upper
    }

    // MARK: System lines

    /// Per-axis settings that come in X, Y, Z order: steps/mm, max rate, acceleration and
    /// max travel. X and Y exchange numbers.
    private static let axisSettingPairs: [Int: Int] = [
        100: 101, 101: 100, 110: 111, 111: 110, 120: 121, 121: 120, 130: 131, 131: 130,
    ]
    /// Settings whose value is an axis mask (bit 0 X, bit 1 Y, bit 2 Z): step pulse
    /// invert, direction invert and homing direction invert.
    private static let maskSettings: Set<Int> = [2, 3, 23]

    private static func systemLine(_ line: String) -> String {
        let body = line.dropFirst()
        if body.hasPrefix("J=") {
            return "$J=" + (gcode(String(body.dropFirst(2))) ?? String(body.dropFirst(2)))
        }
        // Startup lines (`$N0=…`) hold G-code.
        if body.hasPrefix("N"), let eq = body.firstIndex(of: "="),
           body[body.index(after: body.startIndex)..<eq].allSatisfy(\.isNumber) {
            let code = String(body[body.index(after: eq)...])
            return "$" + body[...eq] + (gcode(code) ?? code)
        }
        // Single-axis homing (`$HX`).
        if body.count > 1, body.hasPrefix("H"), body.dropFirst().allSatisfy({ "XYZABCxyzabc".contains($0) }) {
            return "$H" + swapLetters(String(body.dropFirst()))
        }
        // Grbl_ESP32's named settings: `$X/MaxTravel`, `$Stepper/DirInvert=XZ`.
        if let slash = body.firstIndex(of: "/") {
            let group = body[..<slash]
            var name = String(body)
            if group == "X" { name = "Y" + body.dropFirst() }
            if group == "Y" { name = "X" + body.dropFirst() }
            if let eq = name.firstIndex(of: "=") {
                let key = name[..<eq]
                if key.hasSuffix("DirInvert") || key.hasPrefix("Homing/Cycle") {
                    name = key + "=" + swapLetters(String(name[name.index(after: eq)...]))
                }
            }
            return "$" + name
        }
        // Numbered settings: `$130=199.000`, or `$130` on its own.
        let digits = body.prefix(while: \.isNumber)
        guard !digits.isEmpty, let number = Int(digits) else { return line }
        let rest = body.dropFirst(digits.count)
        guard rest.isEmpty || rest.hasPrefix("=") else { return line }
        if let other = axisSettingPairs[number] {
            return "$\(other)" + rest
        }
        if maskSettings.contains(number), rest.hasPrefix("=") {
            let valueText = rest.dropFirst()
            let numeric = valueText.prefix { $0.isNumber || $0 == "." }
            guard let value = Double(numeric), value == value.rounded(), value >= 0 else { return line }
            let mask = Int(value)
            let swappedMask = (mask & ~0b11) | ((mask & 1) << 1) | ((mask & 2) >> 1)
            let decimals = numeric.split(separator: ".", omittingEmptySubsequences: false).dropFirst().first?.count
            let text = decimals.map { String(format: "%.\($0)f", Double(swappedMask)) } ?? String(swappedMask)
            return "$\(number)=" + text + valueText.dropFirst(numeric.count)
        }
        return line
    }

    private static func swapLetters(_ text: String) -> String {
        String(text.map { ch -> Character in
            switch ch {
            case "X": return "Y"
            case "Y": return "X"
            case "x": return "y"
            case "y": return "x"
            default: return ch
            }
        })
    }

    // MARK: Reports

    private static func statusReport(_ line: String) -> String {
        let inner = line.dropFirst().dropLast()
        let fields = inner.split(separator: "|", omittingEmptySubsequences: false).map { field -> String in
            for prefix in ["MPos:", "WPos:", "WCO:"] where field.hasPrefix(prefix) {
                return prefix + swapFirstTwo(String(field.dropFirst(prefix.count)))
            }
            if field.hasPrefix("Pn:") {
                return "Pn:" + swapLetters(String(field.dropFirst(3)))
            }
            return String(field)
        }
        return "<" + fields.joined(separator: "|") + ">"
    }

    /// `[G54:x,y,z]`, `[G92:…]`, `[G28:…]`, `[PRB:x,y,z:1]`: positions in X, Y, Z order.
    private static func coordinateReport(_ line: String) -> String {
        guard line.hasSuffix("]"), let colon = line.firstIndex(of: ":") else { return line }
        let tag = line[line.index(after: line.startIndex)..<colon]
        let positional = ["G54", "G55", "G56", "G57", "G58", "G59", "G28", "G30", "G92", "PRB"]
        guard positional.contains(String(tag)) else { return line }
        let payload = line[line.index(after: colon)..<line.index(before: line.endIndex)]
        let parts = payload.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        var result = "[" + tag + ":" + swapFirstTwo(String(parts[0]))
        if parts.count > 1 { result += ":" + parts[1] }
        return result + "]"
    }

    private static func swapFirstTwo(_ csv: String) -> String {
        var parts = csv.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return csv }
        parts.swapAt(0, 1)
        return parts.joined(separator: ",")
    }
}

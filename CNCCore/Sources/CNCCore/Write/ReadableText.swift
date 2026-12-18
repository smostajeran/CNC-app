import Foundation

/// The words of a web page or a PDF, without what surrounds them.
///
/// This is a reader for ordinary articles, not a browser: it keeps the text of the
/// page's article (or its body), and drops menus, scripts, styles and markup.
public enum ReadableText {
    public struct Page: Equatable, Sendable {
        public var title: String?
        public var text: String

        public init(title: String?, text: String) {
            self.title = title
            self.text = text
        }
    }

    /// Pages larger than this are read only as far as this many characters.
    static let longestPage = 4_000_000

    // MARK: Web pages

    public static func page(html source: String) -> Page {
        var html = String(source.prefix(longestPage))
        let title = firstGroup(#"<title\b[^>]*>(.*?)</title\s*>"#, in: html)
            .map { tidyLines(decodeEntities($0)).replacingOccurrences(of: "\n", with: " ") }
            .flatMap { $0.isEmpty ? nil : $0 }

        html = remove(#"<!--.*?-->"#, from: html)
        for tag in ["script", "style", "noscript", "svg", "template", "iframe", "head"] {
            html = removeElements(tag, from: html)
        }

        // The article if there is one, else the main part, else the body.
        var region = html
        var isArticle = false
        let articles = groups(#"<article\b[^>]*>(.*?)</article\s*>"#, in: html)
        if let longest = articles.max(by: { plainLength($0) < plainLength($1) }), plainLength(longest) > 0 {
            region = longest
            isArticle = true
        } else if let main = firstGroup(#"<main\b[^>]*>(.*?)</main\s*>"#, in: html) {
            region = main
        } else if let body = firstGroup(#"<body\b[^>]*>(.*)"#, in: html) {
            region = body
        }
        // An article's own header usually holds its headline, so it stays.
        for tag in ["nav", "aside", "form", "footer", "button", "select"] + (isArticle ? [] : ["header"]) {
            region = removeElements(tag, from: region)
        }

        region = replace(#"<br\s*/?>"#, in: region, with: "\n")
        region = replace(#"<li\b[^>]*>"#, in: region, with: "\n- ")
        region = replace(
            #"</?(p|div|h[1-6]|li|ul|ol|tr|table|blockquote|section|article|pre|dd|dt|dl|figure|figcaption|hr)\b[^>]*>"#,
            in: region, with: "\n"
        )
        region = replace(#"</(td|th)\s*>"#, in: region, with: " ")
        region = stripTags(region)
        // Footnote numbers and a wiki's edit links mean nothing on paper.
        let words = replace(#"\[(?:\d{1,3}|edit|citation needed|note \d{1,3})\]"#, in: decodeEntities(region), with: "")
        return Page(title: title, text: tidyLines(words))
    }

    // MARK: PDFs

    /// The text of a PDF from the text of each of its pages, with the lines of a
    /// paragraph joined back together.
    public static func pdf(pages: [String]) -> String {
        let lines = pages.flatMap { page -> [String] in
            page.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                .components(separatedBy: "\n").map(collapseSpaces) + [pageEnd]
        }
        let lengths = lines.filter { !$0.isEmpty && $0 != pageEnd }.map(\.count).sorted()
        guard !lengths.isEmpty else { return "" }
        // A full line of this document; a paragraph's last line falls well short of it.
        let full = Double(lengths[min(lengths.count - 1, lengths.count * 4 / 5)])

        var paragraphs: [String] = []
        var current = ""
        func close() {
            if !current.isEmpty { paragraphs.append(current) }
            current = ""
        }
        for line in lines {
            if line == pageEnd {
                // A paragraph can run on over the page; it ends here only if its sentence has.
                if endsSentence(current) { close() }
                continue
            }
            guard !line.isEmpty else {
                close()
                continue
            }
            if startsListItem(line) { close() }
            if current.isEmpty {
                current = line
            } else if current.hasSuffix("-"), current.dropLast().last?.isLetter == true, line.first?.isLowercase == true {
                current = String(current.dropLast()) + line
            } else {
                current += " " + line
            }
            if endsSentence(line), Double(line.count) < full * 0.8 { close() }
        }
        close()
        return paragraphs.joined(separator: "\n")
    }

    /// Stands between one page's lines and the next's.
    private static let pageEnd = "\u{000C}"

    private static func endsSentence(_ text: String) -> Bool {
        guard let last = text.last else { return true }
        return ".!?:;\"”’)".contains(last)
    }

    private static func startsListItem(_ line: String) -> Bool {
        guard let first = line.first else { return false }
        if "•‣▪●◦–-".contains(first) { return line.dropFirst().first == " " }
        return line.range(of: #"^\d{1,2}[.)] "#, options: .regularExpression) != nil
    }

    // MARK: Text

    /// One space between words, no blank lines, no space at either end of a line.
    public static func tidyLines(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map(collapseSpaces)
            .filter { !$0.isEmpty && $0 != "-" }
            .joined(separator: "\n")
    }

    static func collapseSpaces(_ line: String) -> String {
        line.split(whereSeparator: { $0.isWhitespace || $0 == "\u{00A0}" || $0 == "\u{200B}" || $0 == "\u{FEFF}" })
            .joined(separator: " ")
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "mdash": "—", "ndash": "–", "hellip": "…", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "laquo": "«", "raquo": "»", "bull": "•", "middot": "·", "copy": "©", "reg": "®", "trade": "™",
        "euro": "€", "pound": "£", "yen": "¥", "cent": "¢", "deg": "°", "times": "×", "divide": "÷",
        "frac12": "½", "frac14": "¼", "frac34": "¾", "sect": "§", "para": "¶", "shy": "", "ensp": " ",
        "emsp": " ", "thinsp": " ", "zwnj": "", "zwj": "",
        "aacute": "á", "eacute": "é", "iacute": "í", "oacute": "ó", "uacute": "ú",
        "agrave": "à", "egrave": "è", "igrave": "ì", "ograve": "ò", "ugrave": "ù",
        "acirc": "â", "ecirc": "ê", "icirc": "î", "ocirc": "ô", "ucirc": "û",
        "auml": "ä", "euml": "ë", "iuml": "ï", "ouml": "ö", "uuml": "ü", "szlig": "ß",
        "atilde": "ã", "ntilde": "ñ", "otilde": "õ", "ccedil": "ç", "aring": "å", "oslash": "ø", "aelig": "æ",
        "Aacute": "Á", "Eacute": "É", "Iacute": "Í", "Oacute": "Ó", "Uacute": "Ú",
        "Auml": "Ä", "Ouml": "Ö", "Uuml": "Ü", "Ntilde": "Ñ", "Ccedil": "Ç", "Aring": "Å", "Oslash": "Ø",
    ]

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return replace(#"&(#[xX][0-9a-fA-F]{1,6}|#[0-9]{1,7}|[a-zA-Z][a-zA-Z0-9]{1,10});"#, in: text) { found in
            let name = found[1]
            if name.hasPrefix("#") {
                let digits = name.dropFirst()
                let value = digits.first == "x" || digits.first == "X"
                    ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
                guard let value, let scalar = Unicode.Scalar(value), value >= 32 else { return " " }
                return String(Character(scalar))
            }
            return named[name] ?? found[0]
        }
    }

    // MARK: Patterns

    /// What may stand between a tag's name and its closing bracket. A quoted attribute
    /// value can hold a ">" of its own, which must not end the tag.
    private static let attributes = #"(?:[^>"']|"[^"]*"|'[^']*')*"#

    /// Takes out every tag: first reading quoted attributes properly, then, for a tag
    /// with a stray quote in it, up to its first closing bracket.
    private static func stripTags(_ html: String) -> String {
        let careful = replace("</?[a-zA-Z!]" + attributes + ">", in: html, with: "")
        return replace(#"</?[a-zA-Z!][^>]*>"#, in: careful, with: "")
    }

    private static func expression(_ pattern: String) -> NSRegularExpression {
        // Every pattern here writes a tag's attributes as `\b[^>]*>`; read them properly.
        let pattern = pattern.replacingOccurrences(of: #"\b[^>]*>"#, with: #"\b"# + attributes + ">")
        // The patterns are fixed and known to compile.
        return try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
    }

    private static func removeElements(_ tag: String, from html: String) -> String {
        remove("<\(tag)\\b[^>]*>.*?</\(tag)\\s*>", from: html)
    }

    private static func remove(_ pattern: String, from text: String) -> String {
        replace(pattern, in: text, with: "")
    }

    private static func replace(_ pattern: String, in text: String, with template: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return expression(pattern).stringByReplacingMatches(
            in: text, range: range, withTemplate: NSRegularExpression.escapedTemplate(for: template)
        )
    }

    private static func replace(_ pattern: String, in text: String, with made: ([String]) -> String) -> String {
        let whole = text as NSString
        var result = ""
        var at = 0
        for match in expression(pattern).matches(in: text, range: NSRange(location: 0, length: whole.length)) {
            result += whole.substring(with: NSRange(location: at, length: match.range.location - at))
            let found = (0..<match.numberOfRanges).map { index -> String in
                let range = match.range(at: index)
                return range.location == NSNotFound ? "" : whole.substring(with: range)
            }
            result += made(found)
            at = match.range.location + match.range.length
        }
        return result + whole.substring(from: at)
    }

    private static func groups(_ pattern: String, in text: String) -> [String] {
        let whole = text as NSString
        return expression(pattern).matches(in: text, range: NSRange(location: 0, length: whole.length)).compactMap {
            $0.numberOfRanges > 1 && $0.range(at: 1).location != NSNotFound ? whole.substring(with: $0.range(at: 1)) : nil
        }
    }

    private static func firstGroup(_ pattern: String, in text: String) -> String? {
        let whole = text as NSString
        guard let match = expression(pattern).firstMatch(in: text, range: NSRange(location: 0, length: whole.length)),
              match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound
        else { return nil }
        return whole.substring(with: match.range(at: 1))
    }

    private static func plainLength(_ html: String) -> Int {
        stripTags(html).filter { !$0.isWhitespace }.count
    }
}

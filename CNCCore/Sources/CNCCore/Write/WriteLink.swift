import Foundation

/// What was typed where a link goes.
public enum WriteLink: Equatable, Sendable {
    /// Not an address Write can open.
    case none
    /// A page on the web, always over HTTPS.
    case web(URL)
    /// A YouTube video. Its words cannot be read from here; see `docs/write.md`.
    case video

    private static let videoHosts: Set<String> = [
        "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com", "youtu.be",
        "youtube-nocookie.com", "www.youtube-nocookie.com",
    ]

    public static func read(_ typed: String) -> WriteLink {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return .none }

        var address = text
        if let scheme = text.range(of: "://") {
            let name = text[..<scheme.lowerBound].lowercased()
            guard name == "http" || name == "https" else { return .none }
            address = "https" + text[scheme.lowerBound...]
        } else {
            // "javascript:…", "mailto:…" and the like: a colon before any slash or dot.
            if let colon = text.firstIndex(of: ":"),
               !text[..<colon].contains("/"), !text[..<colon].contains(".") {
                return .none
            }
            address = "https://" + text
        }

        guard var parts = URLComponents(string: address), let rawHost = parts.host?.lowercased(), !rawHost.isEmpty
        else { return .none }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard isPublic(host) else { return .none }
        if videoHosts.contains(host) { return .video }
        parts.scheme = "https"
        guard let url = parts.url else { return .none }
        return .web(url)
    }

    /// A name on the open web: not this device, not the local network, not a bare word.
    private static func isPublic(_ host: String) -> Bool {
        if host.contains(":") { return false }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }) else { return false }

        let numbers = labels.compactMap { Int($0) }
        if numbers.count == labels.count {
            guard labels.count == 4, numbers.allSatisfy({ (0...255).contains($0) }) else { return false }
            switch (numbers[0], numbers[1]) {
            case (0, _), (10, _), (127, _), (169, 254), (192, 168): return false
            case (172, 16...31): return false
            default: return true
            }
        }
        guard let last = labels.last, last.count >= 2, last.allSatisfy(\.isLetter) else { return false }
        return true
    }
}

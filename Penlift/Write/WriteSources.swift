import CNCCore
import Foundation
import PDFKit

/// What a link turned out to hold.
enum WriteFetched: Equatable, Sendable {
    case page(String)
    case pdf(Data)
}

enum WriteFetchFailure: Error, Equatable {
    /// The site answered, but not with the page.
    case status(Int)
    case tooLarge
    /// A picture, a video, a download: nothing to read.
    case notText
}

/// Opens a link for Write.
protocol WriteFetcher: Sendable {
    func fetch(_ url: URL) async throws -> WriteFetched
}

/// Opens the link from this device, keeping no cache and no cookies.
struct NetworkWriteFetcher: WriteFetcher {
    private static let session = URLSession(configuration: .ephemeral)
    /// More than this is not a page to write out by hand.
    static let largest = 25_000_000

    func fetch(_ url: URL) async throws -> WriteFetched {
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.setValue(
            "text/html,application/xhtml+xml,application/pdf;q=0.9,text/plain;q=0.8", forHTTPHeaderField: "Accept"
        )
        let (bytes, response) = try await Self.session.bytes(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw WriteFetchFailure.status(http.statusCode)
        }
        if response.expectedContentLength > Int64(Self.largest) { throw WriteFetchFailure.tooLarge }
        var data = Data()
        data.reserveCapacity(max(0, min(Int(response.expectedContentLength), Self.largest)))
        for try await byte in bytes {
            data.append(byte)
            if data.count > Self.largest { throw WriteFetchFailure.tooLarge }
        }
        return try Self.read(data, type: response.mimeType, encoding: response.textEncodingName)
    }

    /// Sorts what came back into a page of text or a PDF.
    static func read(_ data: Data, type: String?, encoding: String?) throws -> WriteFetched {
        let type = type?.lowercased() ?? ""
        if type == "application/pdf" || data.prefix(5) == Data("%PDF-".utf8) { return .pdf(data) }
        guard type.isEmpty || type.hasPrefix("text/") || type.contains("html") || type.contains("xml") else {
            throw WriteFetchFailure.notText
        }
        if let encoding {
            let known = CFStringConvertIANACharSetNameToEncoding(encoding as CFString)
            if known != kCFStringEncodingInvalidId,
               let text = String(
                   data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(known))
               ) {
                return .page(text)
            }
        }
        return .page(String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self))
    }
}

/// Reads the words of a PDF.
enum WritePDF {
    enum Failure: Error, Equatable {
        case unreadable
        case locked
    }

    /// A PDF longer than this is read only this far.
    static let mostPages = 500

    struct Read: Equatable, Sendable {
        var text: String
        var pages: Int
        var title: String?
    }

    static func read(data: Data) throws -> Read {
        guard let document = PDFDocument(data: data) else { throw Failure.unreadable }
        return try read(document)
    }

    static func read(url: URL) throws -> Read {
        guard let document = PDFDocument(url: url) else { throw Failure.unreadable }
        return try read(document)
    }

    private static func read(_ document: PDFDocument) throws -> Read {
        guard !document.isLocked else { throw Failure.locked }
        let count = min(document.pageCount, mostPages)
        let pages = (0..<count).map { document.page(at: $0)?.string ?? "" }
        let title = (document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Read(
            text: ReadableText.pdf(pages: pages), pages: document.pageCount, title: title?.isEmpty == false ? title : nil
        )
    }
}

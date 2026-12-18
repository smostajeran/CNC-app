import CNCCore
import Foundation

/// Where the counts are kept between requests and across restarts: who has asked how
/// often, and what the month has cost. Never what was asked or answered.
public protocol LedgerStore: Sendable {
    /// Throws when what is there cannot be read. A ledger that was never written is empty.
    func load() throws -> AILedger
    func save(_ ledger: AILedger) throws
}

/// One JSON file, replaced whole on every change. Enough for one running copy of the
/// relay and some thousands of customers; more than that wants a database.
public struct FileLedgerStore: LedgerStore {
    public let file: URL

    public init(_ file: URL) {
        self.file = file
    }

    public func load() throws -> AILedger {
        guard FileManager.default.fileExists(atPath: file.path) else { return AILedger() }
        // A file that is there but unreadable stops the service: starting again from
        // nothing would forget the month's spending.
        return try JSONDecoder().decode(AILedger.self, from: Data(contentsOf: file))
    }

    public func save(_ ledger: AILedger) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(ledger).write(to: file, options: .atomic)
    }
}

/// For tests, and for running the relay with nothing kept.
public final class MemoryLedgerStore: LedgerStore, @unchecked Sendable {
    private let lock = NSLock()
    private var ledger = AILedger()

    public init() {}

    public func load() throws -> AILedger {
        lock.withLock { ledger }
    }

    public func save(_ ledger: AILedger) throws {
        lock.withLock { self.ledger = ledger }
    }
}

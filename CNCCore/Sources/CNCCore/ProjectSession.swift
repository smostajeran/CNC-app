import Foundation

/// What the open project is called and whether it holds work its file does not.
///
/// The page and batch as they were last written or read are kept, and the live ones are
/// compared with them. Undoing back to the saved state therefore leaves nothing to save.
public struct ProjectSession: Sendable {
    private var name: String?
    /// `nil` when no file holds this work, so anything at all counts as unsaved.
    private var saved: (page: PageDocument, batch: BatchDocument)?

    /// A new project that has never been saved. `page` and `batch` are its starting state.
    public static func untitled(page: PageDocument, batch: BatchDocument) -> ProjectSession {
        ProjectSession(name: nil, saved: (page, batch))
    }

    /// The project's name as the window shows it.
    public var title: String { name ?? "Untitled" }

    /// The name a save dialog starts with. Always `.penlift`, also for an old `.quill` project.
    public var suggestedFileName: String { title + ".penlift" }

    public func hasUnsavedChanges(page: PageDocument, batch: BatchDocument) -> Bool {
        guard let saved else { return true }
        return saved.page != page || saved.batch != batch
    }

    /// The project was just written to `url`, or just read from it.
    public mutating func synced(page: PageDocument, batch: BatchDocument, with url: URL) {
        name = Self.name(for: url)
        saved = (page, batch)
    }

    /// Autosaved work replaced the page. It belongs to `url` when that project was saved
    /// before, and it stays unsaved until it is written.
    public mutating func recovered(over url: URL?) {
        name = url.map(Self.name(for:))
        saved = nil
    }

    private static func name(for url: URL) -> String {
        url.deletingPathExtension().lastPathComponent
    }
}

/// The list behind Open Recent, newest first, as file paths.
public enum RecentProjects {
    public static let limit = 12

    public struct Entry: Equatable, Sendable, Identifiable {
        public var path: String
        public var title: String
        /// The title, with the folder added when another entry has the same title.
        public var label: String
        public var id: String { path }
    }

    public static func remembering(_ path: String, in list: [String]) -> [String] {
        Array(([path] + list.filter { $0 != path }).prefix(limit))
    }

    /// The entries to show. A project that was moved or deleted is left out.
    public static func menu(_ list: [String], exists: (String) -> Bool) -> [Entry] {
        let urls = list.filter(exists).map { URL(fileURLWithPath: $0) }
        let titles = urls.map { $0.deletingPathExtension().lastPathComponent }
        return zip(urls, titles).map { url, title in
            let shared = titles.filter { $0 == title }.count > 1
            let folder = url.deletingLastPathComponent().lastPathComponent
            return Entry(path: url.path, title: title, label: shared ? "\(title) — \(folder)" : title)
        }
    }
}

/// What the app brings back when it starts.
public enum LaunchRestore: Equatable, Sendable {
    case blank
    case openLast(URL)
    case offerRecovery(over: URL?)

    /// - Parameters:
    ///   - autosaved: when the autosave was written, or `nil` when there is none worth offering.
    ///   - lastProject: the project that was open last, when its file still exists.
    public static func decide(autosaved: Date?, lastProject: (url: URL, modified: Date)?) -> LaunchRestore {
        guard let autosaved else {
            return lastProject.map { .openLast($0.url) } ?? .blank
        }
        guard let lastProject else { return .offerRecovery(over: nil) }
        // A save writes the project right after an autosave; within a second they are the same work.
        return autosaved > lastProject.modified.addingTimeInterval(1)
            ? .offerRecovery(over: lastProject.url)
            : .openLast(lastProject.url)
    }
}

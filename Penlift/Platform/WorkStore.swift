import Foundation

/// Where the app keeps unsaved work and what it remembers about projects between launches:
/// the autosave file, the project that was open last, and the Open Recent list.
struct WorkStore {
    /// Holds the autosave.
    var folder: URL
    var defaults: UserDefaults

    /// The user's own: Application Support and the app's preferences.
    static var standard: WorkStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return WorkStore(folder: support.appendingPathComponent("Penlift", isDirectory: true), defaults: .standard)
    }

    /// The store the app starts with. Developer aid: `Penlift --work-store <directory>`
    /// keeps the autosave and the memory of projects in a place of their own, so a trial
    /// run never touches the user's.
    static var atLaunch: WorkStore {
        let arguments = CommandLine.arguments
        guard let flag = arguments.firstIndex(of: "--work-store"), arguments.indices.contains(flag + 1),
              let defaults = UserDefaults(suiteName: "ae.one52.penlift.work-store") else { return .standard }
        return WorkStore(folder: URL(fileURLWithPath: arguments[flag + 1], isDirectory: true), defaults: defaults)
    }

    var autosaveURL: URL {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("PenliftAutosave.penlift")
    }

    private static let recentProjectsKey = "penlift.recentProjects"
    private static let lastProjectPathKey = "penlift.lastProjectPath"

    var recentProjectPaths: [String] {
        get { defaults.stringArray(forKey: Self.recentProjectsKey) ?? [] }
        nonmutating set { defaults.set(newValue, forKey: Self.recentProjectsKey) }
    }

    /// The saved project that was open last, or `nil` when the work was never saved.
    var lastProjectPath: String? {
        get { defaults.string(forKey: Self.lastProjectPathKey) }
        nonmutating set {
            if let newValue {
                defaults.set(newValue, forKey: Self.lastProjectPathKey)
            } else {
                defaults.removeObject(forKey: Self.lastProjectPathKey)
            }
        }
    }
}

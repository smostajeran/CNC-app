import CNCCore
import Foundation

/// Saving, opening, starting and recovering a project, run against a scratch folder and
/// scratch preferences. No dialog is shown and nothing of the user's is read or written.
@MainActor
enum ProjectRehearsal {
    static func run() -> [String] {
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            if !condition { failures.append(message) }
        }

        let files = FileManager.default
        let scratch = files.temporaryDirectory
            .appendingPathComponent("penlift-project-rehearsal-\(UUID().uuidString)", isDirectory: true)
        let suite = "penlift.rehearsal.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite),
              (try? files.createDirectory(at: scratch, withIntermediateDirectories: true)) != nil else {
            return ["the rehearsal could not make its scratch folder"]
        }
        defer {
            try? files.removeItem(at: scratch)
            defaults.removePersistentDomain(forName: suite)
        }
        let store = WorkStore(folder: scratch.appendingPathComponent("support", isDirectory: true), defaults: defaults)
        let poster = scratch.appendingPathComponent("Poster.penlift")
        let card = scratch.appendingPathComponent("Card.penlift")

        /// A fresh model on the same store: what the next launch of the app would be.
        func launch() -> AppModel { AppModel(workStore: store) }
        func draw(_ name: String, on model: AppModel) {
            model.page.elements.append(
                PageElement(name: name, kind: .svg("<svg/>"), xMm: 20, yMm: 20, layerID: model.page.defaultLayerID)
            )
        }
        func autosaveExists() -> Bool { files.fileExists(atPath: store.autosaveURL.path) }
        /// The timer writes the autosave long after a save; here both happen at once.
        func ageAutosaveForward() {
            try? files.setAttributes(
                [.modificationDate: Date().addingTimeInterval(120)], ofItemAtPath: store.autosaveURL.path
            )
        }
        func x(_ model: AppModel) -> Double? { model.page.elements.first?.xMm }

        // A new project, drawn on and saved.
        let first = launch()
        check(!first.hasUnsavedChanges && first.projectTitle == "Untitled", "a new project is not clean and untitled")
        check(!first.showAutosaveRecoveryAlert, "a first launch offers a recovery")
        draw("Bird", on: first)
        check(first.hasUnsavedChanges, "drawing left no unsaved changes")
        first.performAutosave()
        check(autosaveExists(), "unsaved work was not autosaved")
        first.saveProject(to: poster)
        check(files.fileExists(atPath: poster.path), "Save wrote no file")
        check(!first.hasUnsavedChanges, "the project still has unsaved changes after Save")
        check(first.projectTitle == "Poster", "the saved project is called \(first.projectTitle)")
        check(!autosaveExists(), "the autosave outlived the save")
        first.performAutosave()
        check(!autosaveExists(), "a project with nothing to save was autosaved")
        #if os(macOS)
        check(first.projectURL == poster, "the project does not remember where it was saved")
        check(first.recentProjects.first?.path == poster.path, "the saved project is not first in Open Recent")
        #endif

        // An edit is saved back to the same file without asking where.
        first.page.elements[0].xMm = 45
        check(first.hasUnsavedChanges, "moving the drawing left no unsaved changes")
        first.saveProject()
        check(!first.hasUnsavedChanges, "the edit is still unsaved after Save")
        check((try? PenliftProject.load(from: poster))?.page.elements.first?.xMm == 45, "the edit is not in the file")

        // A save that cannot be written says so and keeps the changes unsaved.
        first.page.elements[0].xMm = 46
        first.saveProject(to: scratch.appendingPathComponent("missing/Nowhere.penlift"))
        check(first.lastError != nil, "a failed save reported nothing")
        check(first.hasUnsavedChanges, "a failed save cleared the unsaved changes")
        first.lastError = nil
        first.page.elements[0].xMm = 45
        check(!first.hasUnsavedChanges, "undoing back to the saved page still counts as unsaved")

        #if os(macOS)
        // The next launch reopens the project.
        let second = launch()
        check(second.projectTitle == "Poster" && x(second) == 45, "the last project was not reopened at launch")
        check(!second.hasUnsavedChanges, "a reopened project has unsaved changes")
        check(!second.showAutosaveRecoveryAlert, "a clean relaunch offers a recovery")

        // The app ends without the question being asked: the autosave is offered.
        second.page.elements[0].xMm = 60
        second.performAutosave()
        ageAutosaveForward()
        let third = launch()
        check(third.showAutosaveRecoveryAlert, "newer autosaved work was not offered at launch")
        check(third.projectTitle == "Poster" && x(third) == 45, "the saved project is not open behind the question")
        check(autosaveExists(), "the autosave was deleted before the question was answered")
        third.acceptAutosaveRecovery()
        check(x(third) == 60, "Recover did not bring the autosaved work back")
        check(third.hasUnsavedChanges, "recovered work does not count as unsaved")
        check(third.projectTitle == "Poster" && third.projectURL == poster, "recovered work lost its project")
        third.saveProject()
        check(!third.hasUnsavedChanges && !autosaveExists(), "saving recovered work left it unsaved or autosaved")
        check((try? PenliftProject.load(from: poster))?.page.elements.first?.xMm == 60, "recovered work is not in the file")

        // Discard keeps the saved project and drops the autosave.
        third.page.elements[0].xMm = 75
        third.performAutosave()
        ageAutosaveForward()
        let fourth = launch()
        check(fourth.showAutosaveRecoveryAlert, "the second autosave was not offered")
        fourth.discardAutosaveRecovery()
        check(x(fourth) == 60 && !fourth.hasUnsavedChanges, "Discard did not leave the saved project open")
        check(!autosaveExists(), "Discard left the autosave behind")
        let model = fourth
        #else
        let model = first
        #endif

        // New with unsaved changes asks first; cancelling changes nothing.
        let before = model.page
        model.page.elements[0].xMm += 5
        let edited = model.page
        model.newProject()
        check(model.pendingProjectChange == .new, "New did not ask about the unsaved changes")
        check(model.page == edited, "New replaced the page before the question was answered")
        model.pendingProjectChange = nil
        check(model.page == edited && model.hasUnsavedChanges, "cancelling New changed the project")

        // Don't Save: a blank, untitled project on the same paper.
        model.newProject()
        model.continueProjectChange(.new, savingFirst: false)
        check(model.page.elements.isEmpty, "New left the old drawing on the page")
        check(model.projectTitle == "Untitled" && model.projectURL == nil, "a new project kept the old name or file")
        check(!model.hasUnsavedChanges, "a new project has unsaved changes")
        check(model.page.format == before.format, "New changed the paper size")
        check(!launch().showAutosaveRecoveryAlert, "work discarded by New was offered at the next launch")
        check(launch().projectTitle == "Untitled", "the launch after New reopened the old project")

        // Never-saved work that was autosaved is offered as an untitled project.
        draw("Sketch", on: model)
        model.performAutosave()
        let recovered = launch()
        check(recovered.showAutosaveRecoveryAlert, "autosaved work that was never saved was not offered")
        recovered.acceptAutosaveRecovery()
        check(recovered.page.elements.first?.name == "Sketch", "the never-saved work did not come back")
        check(recovered.projectTitle == "Untitled" && recovered.hasUnsavedChanges, "recovered untitled work is not unsaved")
        recovered.saveProject(to: card)
        check(recovered.projectTitle == "Card" && !recovered.hasUnsavedChanges, "the recovered work was not saved as Card")

        // Open with nothing to lose opens at once; with unsaved changes, Save writes them first.
        recovered.openProject(at: poster)
        check(recovered.pendingProjectChange == nil && recovered.projectTitle == "Poster", "Open asked with nothing unsaved")
        check(recovered.page.elements.first?.name == "Bird", "Open did not load the project's page")
        recovered.page.elements[0].xMm = 90
        recovered.openProject(at: card)
        check(recovered.pendingProjectChange == .openFile(card), "Open did not ask about the unsaved changes")
        check(recovered.projectTitle == "Poster", "Open replaced the project before the question was answered")
        recovered.continueProjectChange(.openFile(card), savingFirst: true)
        check((try? PenliftProject.load(from: poster))?.page.elements.first?.xMm == 90, "Save in the question did not write the changes")
        check(recovered.projectTitle == "Card" && !recovered.hasUnsavedChanges, "Open did not go on after the save")

        // A project file opened from Finder or Files takes the same path.
        recovered.openArtwork(url: poster)
        check(recovered.projectTitle == "Poster", "a project file opened from outside was not opened as a project")

        // A file that is gone says so and leaves the open project alone.
        recovered.openProject(at: scratch.appendingPathComponent("Gone.penlift"))
        check(recovered.lastError != nil, "opening a missing project reported nothing")
        check(recovered.projectTitle == "Poster" && x(recovered) == 90, "a failed Open changed the open project")
        recovered.lastError = nil

        return failures
    }
}

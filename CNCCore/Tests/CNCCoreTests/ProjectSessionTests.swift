import XCTest
@testable import CNCCore

final class ProjectSessionTests: XCTestCase {
    private func page(with names: [String] = []) -> PageDocument {
        var page = PageDocument(bedOriginX: 0, bedOriginY: 0)
        for name in names {
            page.elements.append(PageElement(name: name, kind: .svg("<svg/>"), layerID: page.defaultLayerID))
        }
        return page
    }

    private let poster = URL(fileURLWithPath: "/Users/someone/Documents/Poster.penlift")
    /// One batch for a whole test: every new `BatchDocument` has its own ids.
    private let batch = BatchDocument()

    // MARK: Unsaved changes

    func testANewProjectHasNothingToSave() {
        let blank = page()
        let session = ProjectSession.untitled(page: blank, batch: batch)
        XCTAssertFalse(session.hasUnsavedChanges(page: blank, batch: batch))
        XCTAssertEqual(session.title, "Untitled")
        XCTAssertEqual(session.suggestedFileName, "Untitled.penlift")
    }

    func testDrawingOnANewProjectLeavesUnsavedChanges() {
        let blank = page()
        let session = ProjectSession.untitled(page: blank, batch: batch)
        var drawn = blank
        drawn.elements.append(PageElement(name: "Bird", kind: .svg("<svg/>"), layerID: blank.defaultLayerID))
        XCTAssertTrue(session.hasUnsavedChanges(page: drawn, batch: batch))
    }

    func testSavingClearsUnsavedChangesAndNamesTheProject() {
        let blank = page()
        var session = ProjectSession.untitled(page: blank, batch: batch)
        var drawn = blank
        drawn.elements.append(PageElement(name: "Bird", kind: .svg("<svg/>"), layerID: blank.defaultLayerID))

        session.synced(page: drawn, batch: batch, with: poster)

        XCTAssertFalse(session.hasUnsavedChanges(page: drawn, batch: batch))
        XCTAssertEqual(session.title, "Poster")
        XCTAssertEqual(session.suggestedFileName, "Poster.penlift")
    }

    func testEditingAfterSavingLeavesUnsavedChangesAgain() {
        let saved = page(with: ["Bird"])
        var session = ProjectSession.untitled(page: page(), batch: batch)
        session.synced(page: saved, batch: batch, with: poster)

        var moved = saved
        moved.elements[0].xMm += 12
        XCTAssertTrue(session.hasUnsavedChanges(page: moved, batch: batch))
    }

    func testUndoingBackToTheSavedPageLeavesNothingToSave() {
        let saved = page(with: ["Bird"])
        var session = ProjectSession.untitled(page: page(), batch: batch)
        session.synced(page: saved, batch: batch, with: poster)

        var moved = saved
        moved.elements[0].xMm += 12
        moved.elements[0].xMm -= 12
        XCTAssertFalse(session.hasUnsavedChanges(page: moved, batch: batch))
    }

    func testAChangedPenIsAnUnsavedChange() {
        let saved = page(with: ["Bird"])
        var session = ProjectSession.untitled(page: page(), batch: batch)
        session.synced(page: saved, batch: batch, with: poster)

        var repenned = saved
        repenned.layers[0].pen.tipWidthMm = 0.8
        XCTAssertTrue(session.hasUnsavedChanges(page: repenned, batch: batch))
    }

    func testAChangedBatchIsAnUnsavedChange() {
        let saved = page(with: ["Bird"])
        var session = ProjectSession.untitled(page: page(), batch: batch)
        session.synced(page: saved, batch: batch, with: poster)

        var paused = batch
        paused.pauseBetweenPages.toggle()
        XCTAssertTrue(session.hasUnsavedChanges(page: saved, batch: paused))
    }

    func testRecoveredWorkIsUnsavedUntilItIsSaved() {
        let recovered = page(with: ["Bird"])
        var session = ProjectSession.untitled(page: page(), batch: batch)
        session.recovered(over: poster)

        // Even when nothing is edited afterwards: the file on disk is older than this.
        XCTAssertTrue(session.hasUnsavedChanges(page: recovered, batch: batch))
        XCTAssertEqual(session.title, "Poster")

        session.synced(page: recovered, batch: batch, with: poster)
        XCTAssertFalse(session.hasUnsavedChanges(page: recovered, batch: batch))
    }

    func testRecoveredWorkThatWasNeverSavedIsUntitled() {
        var session = ProjectSession.untitled(page: page(), batch: batch)
        session.recovered(over: nil)
        XCTAssertEqual(session.title, "Untitled")
        XCTAssertTrue(session.hasUnsavedChanges(page: page(), batch: batch))
    }

    func testTheOldQuillExtensionIsLeftOffTheTitle() {
        var session = ProjectSession.untitled(page: page(), batch: batch)
        session.synced(page: page(), batch: batch, with: URL(fileURLWithPath: "/tmp/Menu card.quill"))
        XCTAssertEqual(session.title, "Menu card")
        XCTAssertEqual(session.suggestedFileName, "Menu card.penlift")
    }

    // MARK: Recent projects

    func testTheNewestProjectGoesFirst() {
        let list = RecentProjects.remembering("/a/Two.penlift", in: ["/a/One.penlift"])
        XCTAssertEqual(list, ["/a/Two.penlift", "/a/One.penlift"])
    }

    func testAProjectOpenedAgainMovesToTheFrontWithoutADuplicate() {
        let list = RecentProjects.remembering("/a/One.penlift", in: ["/a/Two.penlift", "/a/One.penlift"])
        XCTAssertEqual(list, ["/a/One.penlift", "/a/Two.penlift"])
    }

    func testTheRecentListKeepsTwelve() {
        var list: [String] = []
        for index in 1...15 {
            list = RecentProjects.remembering("/a/\(index).penlift", in: list)
        }
        XCTAssertEqual(list.count, 12)
        XCTAssertEqual(list.first, "/a/15.penlift")
        XCTAssertEqual(list.last, "/a/4.penlift")
    }

    func testTheMenuLeavesOutProjectsThatAreGone() {
        let entries = RecentProjects.menu(["/a/Kept.penlift", "/a/Deleted.penlift"]) { $0 == "/a/Kept.penlift" }
        XCTAssertEqual(entries.map(\.title), ["Kept"])
        XCTAssertEqual(entries.map(\.path), ["/a/Kept.penlift"])
    }

    func testTwoProjectsWithOneNameShowTheirFolders() {
        let entries = RecentProjects.menu(
            ["/work/cards/Poster.penlift", "/home/drafts/Poster.penlift", "/home/Menu.penlift"]
        ) { _ in true }
        XCTAssertEqual(entries.map(\.label), ["Poster — cards", "Poster — drafts", "Menu"])
    }

    // MARK: What to bring back at launch

    private let noon = Date(timeIntervalSince1970: 1_800_000_000)

    func testNothingSavedAndNothingAutosavedStartsBlank() {
        XCTAssertEqual(LaunchRestore.decide(autosaved: nil, lastProject: nil), .blank)
    }

    func testTheLastSavedProjectReopens() {
        XCTAssertEqual(
            LaunchRestore.decide(autosaved: nil, lastProject: (poster, noon)),
            .openLast(poster)
        )
    }

    func testAnAutosaveNewerThanTheSavedProjectIsOffered() {
        XCTAssertEqual(
            LaunchRestore.decide(autosaved: noon.addingTimeInterval(90), lastProject: (poster, noon)),
            .offerRecovery(over: poster)
        )
    }

    func testAnAutosaveOlderThanTheSavedProjectIsIgnored() {
        XCTAssertEqual(
            LaunchRestore.decide(autosaved: noon.addingTimeInterval(-90), lastProject: (poster, noon)),
            .openLast(poster)
        )
    }

    func testAnAutosaveWrittenWithTheSaveItselfIsIgnored() {
        // Both files are written within the same second when a save follows an autosave.
        XCTAssertEqual(
            LaunchRestore.decide(autosaved: noon.addingTimeInterval(0.5), lastProject: (poster, noon)),
            .openLast(poster)
        )
    }

    func testAnAutosaveOfWorkThatWasNeverSavedIsOffered() {
        XCTAssertEqual(
            LaunchRestore.decide(autosaved: noon, lastProject: nil),
            .offerRecovery(over: nil)
        )
    }
}

import Foundation

/// One command of the Mac's Plot menu.
public struct MenuCommand: Equatable, Sendable, Identifiable {
    public var action: WorkspaceAction
    public var title: String
    public var enabled: Bool

    public var id: String { title }
}

/// One step of the workflow, as the View menu lists it.
public struct StageCommand: Equatable, Sendable, Identifiable {
    public var stage: WorkspaceStage
    public var title: String
    public var shortcut: Character
    public var selected: Bool
    public var enabled: Bool

    public var id: Int { stage.rawValue }
}

public extension Workspace {
    /// The Plot menu for the screen on show, in groups a divider separates.
    ///
    /// Every command is always listed, so the menu reads the same from one moment to the
    /// next. A command is live only when the screen offers the same action as a button, and
    /// it does exactly what that button does: the menu is a second way to the same place,
    /// never a way round a check.
    static func plotMenu(_ screen: WorkspaceScreen) -> [[MenuCommand]] {
        /// The first of `choices` the screen offers; else the first choice, switched off.
        func command(_ choices: [(WorkspaceAction, String)]) -> MenuCommand {
            for (action, title) in choices {
                if let button = screen.bar.button(action) {
                    return MenuCommand(action: action, title: title, enabled: button.enabled)
                }
            }
            return MenuCommand(action: choices[0].0, title: choices[0].1, enabled: false)
        }
        return [
            [
                command([
                    (.runPreflight, "Run Preflight"), (.goToCheck, "Run Preflight"),
                    (.returnToPreflight, "Run Preflight"),
                ]),
                command([(.alignPen, "Align Pen")]),
                command([(.framePlotArea, "Frame Plot Area")]),
                command([(.startPlot, "Start Plot")]),
            ],
            [
                // One place in the menu for both: a held plot is resumed, a moving one paused.
                command([
                    (.holdPlot, "Pause Plot"), (.resumePlot, "Resume Plot"),
                    (.resumeInterruptedPlot, "Resume Plot"),
                ]),
                // Stopping a plot asks first, so it carries an ellipsis; the others stop at once.
                command([
                    (.requestStop, "Stop Plot…"), (.stopFramePass, "Stop Frame Pass"),
                    (.retryStop, "Try Stop Again"),
                ]),
            ],
            [command([(.homeXY, "Find Home…"), (.homeForResume, "Find Home")])],
        ]
    }

    /// The four steps for the View menu, with ⌘1 to ⌘4.
    static func stageMenu(_ chrome: WorkspaceChrome) -> [StageCommand] {
        chrome.rows.map { row in
            StageCommand(
                stage: row.stage,
                title: row.stage.title,
                shortcut: Character(String(row.stage.rawValue)),
                selected: row.selected,
                enabled: row.enabled
            )
        }
    }
}

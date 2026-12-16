# Projects

A project is one `.penlift` file. It holds the page as it stands: everything drawn, typed,
traced or generated, the paper size and where it sits on the bed, every pen and its settings,
and the batch data. A project saved before the app was renamed (`.quill`) still opens.

## Saving and opening

| | Mac | iPhone and iPad |
|---|---|---|
| New Project | File menu, ⌘N, or the Project menu in the toolbar | the project menu in the top bar |
| Open… | ⌘O, or double-click a `.penlift` file in Finder | the project menu; pick the file in Files |
| Open Recent | File menu and the Project menu; the last twelve projects | not kept |
| Save | ⌘S, or the Save button in the toolbar | **Save…**, which always asks where to put the file |
| Save As… | ⇧⌘S | the same as Save… |

- The Mac window is named after the project and says **Edited** while it has work the file
  does not hold. Undoing back to the saved state clears it.
- On iPhone and iPad the Files picker hands the app a copy, so there is no place to save back
  to and every save asks where to put the file.
- New, Open and Quit ask first when there are unsaved changes: Save, Don't Save or Cancel.
  Cancelling the save dialog that follows cancels the whole step.
- New Project keeps the paper size and its place on the bed, since the sheet has not moved.
- Nothing can be opened or started while a plot or a frame pass is running.

## When the app starts

- The project that was open last is opened again (Mac).
- Unsaved work is copied to an autosave every 30 seconds, and when the app leaves the screen
  on iPhone and iPad. If the app ended without the question being asked, the next launch
  offers to recover that work; the saved project sits behind the question, so Discard leaves
  it open.
- A project with nothing unsaved is never autosaved, and saving or discarding removes the copy.

## For developers

- `ProjectSession`, `RecentProjects` and `LaunchRestore` in `CNCCore` hold the rules and are
  unit-tested. `ProjectRehearsal` runs save, open, new and recovery through the app model on a
  scratch folder as part of `--render-snapshots`.
- `Penlift --work-store <directory>` keeps the autosave and the memory of projects in a place
  of their own, so a trial run never touches the user's.
- Fixtures and the plotter rehearsal build their model with no work store at all. Before this,
  a snapshot run that lasted over 30 seconds could autosave fixture pages over real work.

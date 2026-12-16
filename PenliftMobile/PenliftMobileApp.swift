import SwiftUI
import UIKit

/// Penlift for iPhone and iPad. The workspace, the device layer and the job logic are
/// the Mac app's; this target adds the window, the top bar and the app lifecycle.
@main
struct PenliftMobileApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var hold = BackgroundHold()

    init() {
        // Before launch finishes: a press on the notification's Continue can start the app.
        if !MobileSnapshots.requested { PenChangeNotifier.shared.install() }
    }

    var body: some Scene {
        WindowGroup {
            if MobileSnapshots.requested {
                // Developer aid: draws the screens from fixture state and exits.
                // The app model is never created, so nothing is opened or saved.
                MobileSnapshotRunner()
            } else {
                MobileRootView()
                    .environmentObject(model)
                    .onAppear {
                        // A pen change is announced with a notification; its Continue resumes.
                        PenChangeNotifier.shared.onContinue = { [weak model] in model?.continueAfterPenChange() }
                        model.penChangeAnnouncer = PenChangeNotifier.shared
                    }
                    // Picks up a kept sign-in from the keychain. Sends nothing.
                    .task { await model.startAccount() }
                    .onChange(of: scenePhase) { phase in
                        switch phase {
                        case .background:
                            // iOS suspends the app soon after it leaves the screen, and a
                            // suspended app can neither stream a job nor stop one.
                            hold.begin()
                            model.appMovedToBackground()
                        case .active:
                            hold.end()
                            model.appReturnedToForeground()
                        default:
                            break
                        }
                    }
            }
        }
    }
}

/// Keeps the app running for a moment after it leaves the screen, long enough for the
/// feed hold or stop to reach the controller.
@MainActor
final class BackgroundHold {
    private var task = UIBackgroundTaskIdentifier.invalid

    func begin() {
        end()
        task = UIApplication.shared.beginBackgroundTask(withName: "Hold the plot") { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.end()
        }
    }

    func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}

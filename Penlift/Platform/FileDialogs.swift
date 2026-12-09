import Foundation
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Open and save dialogs. Modal panels on the Mac, the Files picker on iPhone and iPad.
@MainActor
enum FileDialogs {
    /// Asks for one file and hands back a URL that can be read straight away.
    static func open(types: [UTType], message: String? = nil, then use: @escaping (URL) -> Void) {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = false
        if let message { panel.message = message }
        if panel.runModal() == .OK, let url = panel.url {
            use(url)
        }
        #else
        // A copy inside the app's own storage needs no security-scoped access to read.
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        picker.allowsMultipleSelection = false
        present(picker) { url in
            if let url { use(url) }
        }
        #endif
    }

    /// Asks where to save, then writes `contents` there. `saved` is called with the
    /// destination only when the file was written.
    static func save(
        name: String,
        types: [UTType],
        contents: () throws -> Data,
        failed: (Error) -> Void,
        saved: @escaping (URL) -> Void
    ) {
        #if os(macOS)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = types
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try contents().write(to: url, options: .atomic)
            saved(url)
        } catch {
            failed(error)
        }
        #else
        // The Files picker exports an existing file, so write it to a scratch folder first.
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("export-\(UUID().uuidString)", isDirectory: true)
        let scratch = folder.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try contents().write(to: scratch, options: .atomic)
        } catch {
            failed(error)
            return
        }
        let picker = UIDocumentPickerViewController(forExporting: [scratch], asCopy: true)
        present(picker) { url in
            try? FileManager.default.removeItem(at: folder)
            if let url { saved(url) }
        }
        #endif
    }

    #if !os(macOS)
    private static var activeDelegate: PickerDelegate?

    private static func present(_ picker: UIDocumentPickerViewController, finished: @escaping (URL?) -> Void) {
        let delegate = PickerDelegate { url in
            activeDelegate = nil
            finished(url)
        }
        guard let presenter = topViewController() else {
            finished(nil)
            return
        }
        activeDelegate = delegate
        picker.delegate = delegate
        presenter.present(picker, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }

    private final class PickerDelegate: NSObject, UIDocumentPickerDelegate {
        private let finished: (URL?) -> Void

        init(finished: @escaping (URL?) -> Void) {
            self.finished = finished
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finished(urls.first)
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finished(nil)
        }
    }
    #endif
}

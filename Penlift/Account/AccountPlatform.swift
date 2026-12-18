import CNCCore
import Foundation
import Security

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Where the account service is, for this copy of the app.
enum AccountConfiguration {
    /// The HTTPS address of the Sasan Platform, Software Business OS's back end, from the
    /// `Info.plist` key `PenliftAccountServiceURL` (for example `https://api.example.com`). It is
    /// empty until the platform takes customers: accounts are then switched off and the app
    /// sends nothing.
    static var serviceURL: URL? {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "PenliftAccountServiceURL") as? String,
              let url = URL(string: text.trimmingCharacters(in: .whitespaces)),
              url.scheme?.lowercased() == "https", url.host?.isEmpty == false else { return nil }
        return url
    }

    /// The HTTPS address of the service that answers for Penlift's AI with the same
    /// sign-in, from the `Info.plist` key `PenliftAIServiceURL`. Empty: the AI is not offered.
    static var aiServiceURL: URL? {
        guard let text = Bundle.main.object(forInfoDictionaryKey: "PenliftAIServiceURL") as? String,
              let url = URL(string: text.trimmingCharacters(in: .whitespaces)),
              url.scheme?.lowercased() == "https", url.host?.isEmpty == false else { return nil }
        return url
    }

    /// Penlift's public name on the Sasan Platform.
    static let platformProduct = "penlift"

    /// Whether this copy is signed with the Sign in with Apple capability. Set with the
    /// entitlement, by the `Info.plist` key `PenliftAppleSignInEnabled`.
    static var appleSignInEnabled: Bool {
        Bundle.main.object(forInfoDictionaryKey: "PenliftAppleSignInEnabled") as? Bool ?? false
    }

    static let termsURL = URL(string: "https://penlifts.com/terms")!
    static let privacyURL = URL(string: "https://penlifts.com/privacy")!
    static let supportURL = URL(string: "https://penlifts.com/support")!

    @MainActor static var clientName: String {
        "Penlift/\(BuildInfo.shortVersion) (\(DeviceFacts.platform.rawValue))"
    }
}

/// Sends account requests over HTTPS, keeping no cache, no cookies and no credentials of
/// its own. It is the only thing in the app that talks to the account service.
struct URLSessionAccountTransport: AccountHTTPTransport {
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 40
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    func send(_ request: AccountHTTPRequest) async throws -> AccountHTTPResponse {
        guard request.url.scheme?.lowercased() == "https" else { throw AccountError.unavailable }
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.httpBody = request.body
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        do {
            let (data, response) = try await Self.session.data(for: urlRequest)
            guard let http = response as? HTTPURLResponse else { throw AccountError.offline }
            var headers: [String: String] = [:]
            for (name, value) in http.allHeaderFields {
                if let name = name as? String, let value = value as? String { headers[name] = value }
            }
            return AccountHTTPResponse(status: http.statusCode, headers: headers, body: data)
        } catch let error as AccountError {
            throw error
        } catch {
            // No route, no answer, a failed TLS check: the service was not reached.
            throw AccountError.offline
        }
    }
}

/// One generic-password item in the keychain, on this device only and never synced.
private struct KeychainItem {
    let account: String
    private let service = "ae.one52.penlift.account"

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func read() -> Data? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var found: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess else { return nil }
        return found as? Data
    }

    func write(_ data: Data) -> Bool {
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        var added = query
        added[kSecValueData as String] = data
        added[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(added as CFDictionary, nil) == errSecSuccess
    }

    func remove() {
        SecItemDelete(query as CFDictionary)
    }
}

/// The session's tokens and the profile last seen, in the user's keychain. They are
/// never written to a file, a preference, a project or a log.
struct KeychainCredentialStore: AccountCredentialStore {
    private let item = KeychainItem(account: "session")

    func load() -> AccountCredentials? {
        guard let data = item.read() else { return nil }
        return try? AccountJSON.decoder().decode(AccountCredentials.self, from: data)
    }

    func save(_ credentials: AccountCredentials) -> Bool {
        guard let data = try? AccountJSON.encoder().encode(credentials) else { return false }
        return item.write(data)
    }

    func clear() {
        item.remove()
    }
}

/// The random identifier this copy of the app made for itself. It is created the first
/// time it is needed, which is when someone starts a sign-in, and not before.
struct KeychainInstallationIdentity: InstallationIdentityStore {
    private let item = KeychainItem(account: "installation-id")

    func installationId() -> String {
        if let data = item.read(), let id = String(data: data, encoding: .utf8), !id.isEmpty { return id }
        let id = UUID().uuidString.lowercased()
        _ = item.write(Data(id.utf8))
        return id
    }
}

/// What this copy of the app can say about the device it runs on, for the owner to
/// register. All of it is on show before anything is sent.
@MainActor
enum DeviceFacts {
    static var platform: DevicePlatform {
        #if os(macOS)
        return .mac
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? .ipad : .iphone
        #endif
    }

    /// A name to start from; the owner can change it before registering.
    static var suggestedName: String {
        #if os(macOS)
        return Host.current().localizedName ?? "Mac"
        #else
        return UIDevice.current.name
        #endif
    }

    /// The model identifier, such as "Mac15,6" or "iPhone16,1". It names a model, not a device.
    static var model: String? {
        #if os(macOS)
        let key = "hw.model"
        #else
        let key = "hw.machine"
        #endif
        var size = 0
        guard sysctlbyname(key, nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname(key, &bytes, &size, nil, 0) == 0 else { return nil }
        let text = String(cString: bytes)
        return text.isEmpty ? nil : text
    }

    static var osVersion: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let patch = version.patchVersion == 0 ? "" : ".\(version.patchVersion)"
        #if os(macOS)
        let system = "macOS"
        #else
        let system = UIDevice.current.userInterfaceIdiom == .pad ? "iPadOS" : "iOS"
        #endif
        return "\(system) \(version.majorVersion).\(version.minorVersion)\(patch)"
    }

    static var appVersion: String {
        "\(BuildInfo.shortVersion) (\(BuildInfo.buildNumber))"
    }

    static var descriptor: DeviceDescriptor {
        DeviceDescriptor(
            name: suggestedName, platform: platform, model: model,
            osVersion: osVersion, appVersion: appVersion
        )
    }
}

extension DevicePlatform {
    var symbol: String {
        switch self {
        case .mac: return "laptopcomputer"
        case .ipad: return "ipad"
        case .iphone: return "iphone"
        }
    }

    /// "this Mac", "this iPad", "this iPhone".
    var thisDevice: String { "this \(title)" }
}

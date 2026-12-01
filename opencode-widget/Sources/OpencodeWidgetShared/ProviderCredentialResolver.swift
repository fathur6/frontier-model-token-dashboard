import Foundation

/// Where a provider credential actually came from, so Settings can describe the
/// real source instead of assuming the widget saved it itself.
public enum ProviderCredentialOrigin: String, Sendable, Equatable {
    /// Saved through the widget's own Settings window.
    case widgetKeychain
    /// Read from OpenCode's auth file; shared with the CLI, never mutated here.
    case openCodeAuthFile

    /// Wording for the provider row in Settings.
    public var summary: String {
        switch self {
        case .widgetKeychain:
            "Configured"
        case .openCodeAuthFile:
            "Configured · OpenCode auth.json"
        }
    }
}

public struct ResolvedProviderCredential: Sendable, Equatable {
    public let credential: String
    public let origin: ProviderCredentialOrigin

    public init(credential: String, origin: ProviderCredentialOrigin) {
        self.credential = credential
        self.origin = origin
    }
}

public struct ProviderCredentialResolver: Sendable {
    public static var defaultAuthPath: String {
        "\(NSHomeDirectory())/.local/share/opencode/auth.json"
    }

    private let store: any ProviderCredentialStore
    private let authPath: String

    public init(
        store: any ProviderCredentialStore = KeychainProviderCredentialStore(),
        authPath: String = ProviderCredentialResolver.defaultAuthPath
    ) {
        self.store = store
        self.authPath = authPath
    }

    /// Resolves one provider from the app Keychain before reading its legacy value.
    /// The legacy OpenCode auth file is never written or deleted by this boundary.
    public func resolve(_ provider: ProviderID) async -> String? {
        await resolveWithOrigin(provider)?.credential
    }

    /// Same precedence as `resolve`, but reports which source answered so the
    /// Settings row can say whether the key is the widget's or OpenCode's.
    public func resolveWithOrigin(_ provider: ProviderID) async -> ResolvedProviderCredential? {
        if case let .value(credential) = await store.read(for: provider) {
            return ResolvedProviderCredential(credential: credential, origin: .widgetKeychain)
        }
        guard let legacy = AuthReader.readLegacyKey(for: provider, authPath: authPath) else {
            return nil
        }
        return ResolvedProviderCredential(credential: legacy, origin: .openCodeAuthFile)
    }
}

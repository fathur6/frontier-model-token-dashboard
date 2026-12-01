import Foundation
import Observation

public enum ProviderID: String, CaseIterable, Sendable {
    case deepseek
    case minimax
    case openAI

    fileprivate var displayPreferenceKey: String {
        switch self {
        case .deepseek:
            "provider-card-visible.deepseek"
        case .minimax:
            "provider-card-visible.minimax"
        case .openAI:
            "provider-card-visible.openai"
        }
    }
}

@Observable
public final class ProviderDisplayPreferences {
    /// Which MiniMax figure the menu card reports. A pay-as-you-go account only
    /// has API credit, a Coding Plan only has a prompt allowance, so showing both
    /// unconditionally put an "unavailable" line on most setups.
    public enum MiniMaxDisplayMode: String, CaseIterable, Sendable {
        case credit
        case plan
        case both

        public var label: String {
            switch self {
            case .credit: "API Credit"
            case .plan: "Token Plan"
            case .both: "Both"
            }
        }
    }

    private static let miniMaxModeKey = "provider-minimax-display-mode"

    private let defaults: UserDefaults
    private var visibility: [ProviderID: Bool]
    private var miniMaxMode: MiniMaxDisplayMode

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.visibility = Dictionary(uniqueKeysWithValues: ProviderID.allCases.map {
            ($0, defaults.object(forKey: $0.displayPreferenceKey) as? Bool ?? true)
        })
        self.miniMaxMode = defaults.string(forKey: Self.miniMaxModeKey)
            .flatMap(MiniMaxDisplayMode.init(rawValue:)) ?? .both
    }

    public func isCardVisible(_ provider: ProviderID) -> Bool {
        visibility[provider] ?? true
    }

    public func setCardVisible(_ isVisible: Bool, for provider: ProviderID) {
        visibility[provider] = isVisible
        defaults.set(isVisible, forKey: provider.displayPreferenceKey)
    }

    public func miniMaxDisplayMode() -> MiniMaxDisplayMode {
        miniMaxMode
    }

    public func setMiniMaxDisplayMode(_ mode: MiniMaxDisplayMode) {
        miniMaxMode = mode
        defaults.set(mode.rawValue, forKey: Self.miniMaxModeKey)
    }
}

public enum ProviderCardLayout {
    public static func visibleCards(preferences: ProviderDisplayPreferences) -> [ProviderID] {
        ProviderID.allCases.filter(preferences.isCardVisible)
    }
}

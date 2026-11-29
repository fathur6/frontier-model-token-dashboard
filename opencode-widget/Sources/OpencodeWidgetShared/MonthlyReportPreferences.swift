import Foundation

/// User-configurable settings for the month-end quota email. The report is only
/// sent when the feature is enabled and the recipient parses as an address.
public struct MonthlyReportSettings: Equatable, Sendable {
    public var isEnabled: Bool
    public var recipient: String

    public init(isEnabled: Bool = true, recipient: String = "") {
        self.isEnabled = isEnabled
        self.recipient = recipient
    }

    public var normalizedRecipient: String {
        recipient.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var hasValidRecipient: Bool {
        MonthlyReportRecipient.isValid(normalizedRecipient)
    }

    /// Address to send to, or `nil` when the email is off or the address is unusable.
    public var effectiveRecipient: String? {
        guard isEnabled, hasValidRecipient else { return nil }
        return normalizedRecipient
    }
}

public enum MonthlyReportRecipient {
    /// Deliberately conservative: one `@`, no whitespace, a dotted domain, and
    /// RFC length limits. It is not a full RFC 5322 parser.
    public static func isValid(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 254,
              !trimmed.contains(where: \.isWhitespace) else { return false }
        let parts = trimmed.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let local = parts[0]
        let domain = parts[1]
        guard !local.isEmpty, local.count <= 64,
              !domain.isEmpty, domain.contains("."),
              !domain.hasPrefix("."), !domain.hasSuffix(".") else { return false }
        return true
    }
}

/// Small UserDefaults-backed store shared by Settings and the monthly reporter.
/// The reporter loads on every run, so a change in Settings applies immediately
/// without restarting the app.
public final class MonthlyReportStore: @unchecked Sendable {
    public static let shared = MonthlyReportStore()

    public enum Key {
        public static let enabled = "monthly-report.enabled"
        public static let recipient = "monthly-report.recipient"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> MonthlyReportSettings {
        MonthlyReportSettings(
            isEnabled: defaults.object(forKey: Key.enabled) as? Bool ?? true,
            recipient: defaults.string(forKey: Key.recipient) ?? ""
        )
    }

    public func save(_ settings: MonthlyReportSettings) {
        defaults.set(settings.isEnabled, forKey: Key.enabled)
        defaults.set(settings.recipient, forKey: Key.recipient)
    }
}

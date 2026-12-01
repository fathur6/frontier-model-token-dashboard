import AppKit

/// Guards against a second copy of the widget owning the menu bar.
///
/// The LaunchAgent used to run the binary on a 900s interval. Because a menu bar
/// app never exits on its own, every interval spawned an extra instance, each
/// with its own status item and its own `MenuBarState`. Settings therefore
/// looked broken: a toggle only updated the instance whose Settings window was
/// open while the other instances kept rendering stale cards.
@MainActor
enum SingleInstanceGuard {
    struct ProcessIdentity: Equatable {
        let processIdentifier: pid_t
        let isTerminated: Bool
    }

    /// Pure decision so the rule can be tested without real processes.
    static func isDuplicate(currentProcessIdentifier: pid_t, otherProcesses: [ProcessIdentity]) -> Bool {
        otherProcesses.contains {
            $0.processIdentifier != currentProcessIdentifier && !$0.isTerminated
        }
    }

    /// Returns false when the bundle identifier is unavailable (for example a
    /// bare `swift run` binary), because then the launch cannot be attributed.
    static func isDuplicate(
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        currentProcessIdentifier: pid_t = getpid()
    ) -> Bool {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return false }
        let others = NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleIdentifier)
            .map { ProcessIdentity(processIdentifier: $0.processIdentifier, isTerminated: $0.isTerminated) }
        return isDuplicate(currentProcessIdentifier: currentProcessIdentifier, otherProcesses: others)
    }

    /// Waits for a shutting-down predecessor to disappear before giving up.
    ///
    /// Quitting and immediately reopening used to produce a launch that saw the
    /// old instance still listed as running, declined to become primary, and
    /// never created a menu bar item — leaving no widget at all. Polling briefly
    /// turns that race into a normal start.
    @MainActor
    static func waitUntilSoleInstance(
        timeout: TimeInterval,
        pollInterval: TimeInterval = 0.1,
        now: () -> Date = Date.init,
        sleep: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
        isDuplicate: (() -> Bool)? = nil
    ) -> Bool {
        let duplicateCheck = isDuplicate ?? { SingleInstanceGuard.isDuplicate() }
        let deadline = now().addingTimeInterval(timeout)
        while duplicateCheck() {
            guard now() < deadline else { return false }
            sleep(pollInterval)
        }
        return true
    }
}

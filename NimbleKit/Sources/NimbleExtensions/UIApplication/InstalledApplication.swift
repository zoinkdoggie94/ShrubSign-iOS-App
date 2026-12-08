import Foundation

public struct InstalledApplication: Sendable {
    public let bundlePath: String?
    public let buildVersion: String?
    public let registrationDate: Date?

    public init(bundlePath: String?, buildVersion: String?, registrationDate: Date? = nil) {
        self.bundlePath = bundlePath
        self.buildVersion = buildVersion
        self.registrationDate = registrationDate
    }

    /// Use evidence that the registration belongs to this install attempt.
    public func confirmsInstall(
        expectedBuild: String?,
        previous: Self?,
        wasAbsent: Bool,
        registrationReappeared: Bool = false,
        handoffDate: Date? = nil,
        receivedInstallEvent: Bool = false
    ) -> Bool {
        if let expectedBuild, let buildVersion, !Self.matchesBuild(buildVersion, expected: expectedBuild) { return false }
        if receivedInstallEvent || wasAbsent || registrationReappeared { return true }

        // Same-build reinstalls can preserve the bundle path and never disappear
        // between polls. A new registration during this hand-off is evidence too.
        if let handoffDate, let registrationDate,
           registrationDate >= handoffDate.addingTimeInterval(-1),
           previous?.registrationDate.map({ registrationDate > $0 }) ?? true {
            return true
        }

        guard let previous else { return false }
        if let bundlePath, let oldPath = previous.bundlePath, bundlePath != oldPath { return true }
        if let expectedBuild, let oldBuild = previous.buildVersion {
            return buildVersion.map { Self.matchesBuild($0, expected: expectedBuild) } == true
                && !Self.matchesBuild(oldBuild, expected: expectedBuild)
        }
        return false
    }
    public static func confirmsInstalledState(
        deliveryComplete: Bool, previouslyInstalled: Bool?, observedAbsentDuringAttempt: Bool,
        installed: Bool?, placeholder: Bool?
    ) -> Bool {
        deliveryComplete && installed == true && placeholder != true
            && (previouslyInstalled == false || observedAbsentDuringAttempt)
    }

    /// A placeholder transition is useful only with a positive installed state
    /// and attempt-specific evidence. Transfer completion alone cannot pass.
    public static func confirmsPlaceholderTransition(
        deliveryComplete: Bool, sawPlaceholder: Bool, placeholder: Bool?,
        installed: Bool?, registration: Self?, expectedBuild: String?,
        previouslyInstalled: Bool?, observedAbsentDuringAttempt: Bool,
        systemProgressCompleted: Bool
    ) -> Bool {
        guard deliveryComplete, sawPlaceholder, placeholder != true else { return false }
        guard registration != nil || (installed == true && placeholder == false) else { return false }
        if let expectedBuild, let observed = registration?.buildVersion,
           !matchesBuild(observed, expected: expectedBuild) { return false }
        // A failed reinstall can restore the old app. Require terminal system
        // progress if the previous installation was present or uncertain.
        return previouslyInstalled == false || systemProgressCompleted
            || (previouslyInstalled == nil && observedAbsentDuringAttempt && registration != nil)
    }

    public static func matchesBuild(_ observed: String, expected: String) -> Bool {
        let actual = observed.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = expected.trimmingCharacters(in: .whitespacesAndNewlines)
        if actual == target { return true }

        // LaunchServices may omit trailing zero components from a numeric CFBundleVersion.
        func numericComponents(_ build: String) -> [UInt64]? {
            let values = build.split(separator: ".", omittingEmptySubsequences: false)
            let components = values.compactMap { UInt64($0) }
            guard !components.isEmpty, components.count == values.count,
                  values.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
            var normalized = components
            while normalized.count > 1, normalized.last == 0 { normalized.removeLast() }
            return normalized
        }
        guard let actualParts = numericComponents(actual), let targetParts = numericComponents(target) else {
            return false
        }
        return actualParts == targetParts
    }

}

/// A bounded estimate, independent of HTTP retries and UI progress high-water marks.
/// This policy never produces a verified result; registration checks run first.
public enum InstallationEstimate: Equatable {
    case waiting, probable, unconfirmed

    public static func evaluate(elapsed: TimeInterval, packageBytes: Int,
                                placeholder: Bool?, buildMismatch: Bool,
                                currentProgress: Double?) -> Self {
        guard elapsed.isFinite, elapsed >= 0, packageBytes > 0 else { return .waiting }
        let delay = InstalledApplication.probableCompletionDelay(packageBytes: packageBytes)
        guard elapsed >= delay else { return .waiting }
        let active = currentProgress.map { $0.isFinite && $0 > 0 && $0 < 1 } ?? false
        if placeholder == true || buildMismatch || active {
            // Give positive evidence of ongoing installation more time, but never wait forever.
            return elapsed >= 120 ? .unconfirmed : .waiting
        }
        return .probable
    }
}

extension InstalledApplication {
    public static func probableCompletionDelay(packageBytes: Int) -> TimeInterval {
        min(60, max(12, Double(max(0, packageBytes)) / 16_000_000))
    }
}

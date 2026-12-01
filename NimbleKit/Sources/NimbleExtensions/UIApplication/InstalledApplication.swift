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
        if let expectedBuild, let buildVersion, expectedBuild != buildVersion { return false }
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
            return buildVersion == expectedBuild && oldBuild != expectedBuild
        }
        return false
    }
}

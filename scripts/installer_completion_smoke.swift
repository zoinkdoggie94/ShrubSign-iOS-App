import Foundation

@main
struct InstallerCompletionSmoke {
    static func main() {
        precondition(InstalledApplication.probableCompletionDelay(packageBytes: 1) == 12)
        precondition(InstalledApplication.probableCompletionDelay(packageBytes: 800_000_000) == 50)
        precondition(InstalledApplication.probableCompletionDelay(packageBytes: Int.max) == 60)
        func estimate(_ elapsed: Double, bytes: Int = 1, placeholder: Bool? = nil,
                      mismatch: Bool = false, progress: Double? = nil) -> InstallationEstimate {
            InstallationEstimate.evaluate(elapsed: elapsed, packageBytes: bytes,
                placeholder: placeholder, buildMismatch: mismatch, currentProgress: progress)
        }
        precondition(estimate(11) == .waiting)
        precondition(estimate(12) == .probable)
        precondition(estimate(200, bytes: 0) == .waiting) // No completed package.
        precondition(estimate(20, placeholder: true) == .waiting)
        precondition(estimate(120, placeholder: true) == .unconfirmed)
        precondition(estimate(120, mismatch: true) == .unconfirmed)
        precondition(estimate(20, progress: 0.8) == .waiting)
        precondition(estimate(120, progress: 0.8) == .unconfirmed)
        precondition(estimate(20, progress: nil) == .probable) // Previously observed progress disappears.
        precondition(estimate(20, progress: 0) == .probable) // Never verified.
        precondition(estimate(20, progress: 1) == .probable)
        precondition(estimate(49, bytes: 800_000_000) == .waiting)
        precondition(estimate(50, bytes: 800_000_000) == .probable)
        precondition(estimate(.nan) == .waiting)
        precondition(estimate(-1) == .waiting)

        var tracker = InstallationSettlingTracker()
        func sample(_ time: Double, progress: Double? = nil, foreground: Bool = true,
                    mismatch: Bool = false) -> InstallationEstimate {
            tracker.observe(elapsed: time, packageBytes: 1, placeholder: nil,
                buildMismatch: mismatch, progress: progress, foreground: foreground)
        }
        precondition(sample(12) == .waiting) // One missing response cannot finish.
        precondition(sample(15) == .waiting)
        precondition(sample(18) == .probable)
        tracker = InstallationSettlingTracker()
        precondition(sample(12, progress: 0.8) == .waiting)
        precondition(sample(16) == .waiting) // Disappearance needs a settling window.
        precondition(sample(20) == .waiting)
        precondition(sample(24) == .probable)
        tracker = InstallationSettlingTracker()
        precondition(sample(12) == .waiting)
        precondition(sample(16, foreground: false) == .waiting)
        precondition(sample(20) == .waiting)
        precondition(sample(24) == .waiting)
        precondition(sample(28) == .probable)
        tracker = InstallationSettlingTracker()
        precondition(sample(12) == .waiting)
        precondition(sample(30) == .waiting) // Long suspension breaks continuity.
        precondition(sample(30) == .waiting) // Duplicate sampling cannot add evidence.
        precondition(sample(120, mismatch: true) == .unconfirmed)
        tracker = InstallationSettlingTracker()
        precondition(sample(120, foreground: false) == .unconfirmed)

        let previous = InstalledApplication(bundlePath: "/old/App.app", buildVersion: "3")
        let reinstalled = InstalledApplication(bundlePath: "/new/App.app", buildVersion: "3")
        let updated = InstalledApplication(bundlePath: "/old/App.app", buildVersion: "4")
        let versionHidden = InstalledApplication(bundlePath: "/new/App.app", buildVersion: nil)
        let pathHidden = InstalledApplication(bundlePath: nil, buildVersion: "3")

        precondition(reinstalled.confirmsInstall(expectedBuild: "3", previous: previous, wasAbsent: false))
        precondition(updated.confirmsInstall(expectedBuild: "4", previous: previous, wasAbsent: false))
        precondition(versionHidden.confirmsInstall(expectedBuild: "3", previous: previous, wasAbsent: false))
        precondition(pathHidden.confirmsInstall(expectedBuild: "3", previous: nil, wasAbsent: true))
        precondition(!previous.confirmsInstall(expectedBuild: "3", previous: previous, wasAbsent: false))
        precondition(previous.confirmsInstall(expectedBuild: "3", previous: previous, wasAbsent: false, registrationReappeared: true))
        precondition(!previous.confirmsInstall(expectedBuild: "4", previous: previous, wasAbsent: false, registrationReappeared: true))
        precondition(!reinstalled.confirmsInstall(expectedBuild: "4", previous: previous, wasAbsent: false))
        precondition(!reinstalled.confirmsInstall(expectedBuild: "3", previous: nil, wasAbsent: false))
        precondition(!pathHidden.confirmsInstall(expectedBuild: "3", previous: previous, wasAbsent: false))
        let handoff = Date(timeIntervalSince1970: 100)
        let oldRegistration = InstalledApplication(bundlePath: "/same/App.app", buildVersion: "3",
                                                     registrationDate: handoff.addingTimeInterval(-60))
        let sameBuildReinstall = InstalledApplication(bundlePath: "/same/App.app", buildVersion: "3",
                                                       registrationDate: handoff.addingTimeInterval(2))

        precondition(sameBuildReinstall.confirmsInstall(expectedBuild: "3", previous: oldRegistration,
                                                        wasAbsent: false, handoffDate: handoff))
        precondition(!oldRegistration.confirmsInstall(expectedBuild: "3", previous: oldRegistration,
                                                        wasAbsent: false, handoffDate: handoff))
        precondition(!sameBuildReinstall.confirmsInstall(expectedBuild: "3", previous: sameBuildReinstall,
                                                         wasAbsent: false, handoffDate: handoff))
        precondition(oldRegistration.confirmsInstall(expectedBuild: "3", previous: oldRegistration,
                                                      wasAbsent: false, receivedInstallEvent: true))
        precondition(!oldRegistration.confirmsInstall(expectedBuild: "4", previous: oldRegistration,
                                                       wasAbsent: false, receivedInstallEvent: true))
        precondition(InstalledApplication.matchesBuild("42", expected: "42.0.0"))
        precondition(InstalledApplication.matchesBuild(" 1.2 ", expected: "1.2.0"))
        precondition(!InstalledApplication.matchesBuild("42", expected: "42.0.1"))
        precondition(!InstalledApplication.matchesBuild("1..2", expected: "1.2"))
        precondition(!InstalledApplication.matchesBuild("2a1", expected: "2"))
        precondition(previous.confirmsInstall(expectedBuild: "3.0", previous: nil,
                                              wasAbsent: false, receivedInstallEvent: true))
        var delivery = PayloadDelivery(totalBytes: 100)
        precondition(!delivery.isComplete && delivery.deliveredBytes == 0)
        precondition(delivery.responseBytes(partial: false, contentRange: nil) == 0..<100)
        precondition(delivery.responseBytes(partial: true, contentRange: "bytes 30-59/100") == 30..<60)
        precondition(delivery.responseBytes(partial: true, contentRange: "bytes 30-59/120") == nil)
        precondition(delivery.responseBytes(partial: true, contentRange: "bytes 0-100/100") == nil)
        delivery.record(30..<60)
        delivery.record(10..<40)
        delivery.record(30..<60)
        precondition(delivery.deliveredBytes == 50 && !delivery.isComplete)
        delivery.record(60..<100)
        precondition(delivery.deliveredBytes == 90 && !delivery.isComplete)
        delivery.record(0..<10)
        precondition(delivery.isComplete && delivery.deliveredBytes == 100)
        var streaming = PayloadDelivery(totalBytes: 100)
        let full = UUID()
        streaming.begin(full, bytes: 0..<100)
        precondition(streaming.recordWrite(full, count: 35))
        precondition(streaming.streamedBytes == 35 && streaming.deliveredBytes == 0)
        precondition(!streaming.recordWrite(full, count: 66))
        let overlap = UUID()
        streaming.begin(overlap, bytes: 20..<60)
        precondition(streaming.recordWrite(overlap, count: 40))
        streaming.end(overlap, succeeded: true)
        precondition(streaming.streamedBytes == 60 && streaming.deliveredBytes == 40)
        streaming.end(full, succeeded: false)
        precondition(streaming.streamedBytes == 40 && !streaming.isComplete)
        let retry = UUID()
        streaming.begin(retry, bytes: 0..<100)
        precondition(streaming.recordWrite(retry, count: 100))
        precondition(!streaming.isComplete)
        streaming.end(retry, succeeded: true)
        precondition(streaming.isComplete)
        precondition(InstalledApplication.confirmsInstalledState(deliveryComplete: true, previouslyInstalled: false,
                            observedAbsentDuringAttempt: false, installed: true, placeholder: nil))
        precondition(!InstalledApplication.confirmsInstalledState(deliveryComplete: true, previouslyInstalled: true,
                            observedAbsentDuringAttempt: false, installed: true, placeholder: false))
        precondition(!InstalledApplication.confirmsInstalledState(deliveryComplete: true, previouslyInstalled: false,
                            observedAbsentDuringAttempt: false, installed: true, placeholder: true))
        precondition(!InstalledApplication.confirmsInstalledState(deliveryComplete: true, previouslyInstalled: false,
                            observedAbsentDuringAttempt: false, installed: nil, placeholder: nil))
        precondition(!InstalledApplication.confirmsInstalledState(deliveryComplete: false, previouslyInstalled: false,
                            observedAbsentDuringAttempt: false, installed: true, placeholder: false))
        func placeholderResult(delivery: Bool = true, saw: Bool = true, placeholder: Bool? = false,
                               installed: Bool? = true, registration: InstalledApplication? = previous,
                               expected: String? = "3", prior: Bool? = true, absent: Bool = false,
                               complete: Bool = false) -> Bool {
            InstalledApplication.confirmsPlaceholderTransition(
                deliveryComplete: delivery, sawPlaceholder: saw, placeholder: placeholder,
                installed: installed, registration: registration, expectedBuild: expected,
                previouslyInstalled: prior, observedAbsentDuringAttempt: absent,
                systemProgressCompleted: complete)
        }
        precondition(placeholderResult(prior: false))
        precondition(placeholderResult(complete: true))
        precondition(placeholderResult(prior: nil, absent: true))
        precondition(!placeholderResult())
        precondition(!placeholderResult(absent: true))
        precondition(!placeholderResult(delivery: false, complete: true))
        precondition(!placeholderResult(saw: false, complete: true))
        precondition(!placeholderResult(placeholder: true, complete: true))
        precondition(!placeholderResult(expected: "4", complete: true))
        precondition(!placeholderResult(placeholder: nil, registration: nil, complete: true))
        precondition(placeholderResult(registration: nil, prior: false))
        print("Install completion regression checks passed.")
    }
}

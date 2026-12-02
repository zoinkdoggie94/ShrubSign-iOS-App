import Foundation

@main
struct InstallerCompletionSmoke {
    static func main() {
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
        print("Install completion regression checks passed.")
    }
}

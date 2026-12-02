//
//  UIApplication+open.swift
//  Feather
//
//  Created by samara on 21.04.2025.
//

import Foundation
import UIKit.UIApplication
import ObjectiveC

extension UIApplication {
	/// Opens an app with an identifier
	/// - Parameter identifier: Application identifier
	static public func openApp(with identifier: String) {
		let classNameBase64 = "TFNBcHBsaWNhdGlvbldvcmtzcGFjZQ==" 			// LSApplicationWorkspace
		let defaultSelectorBase64 = "ZGVmYXVsdFdvcmtzcGFjZQ=="     			// defaultWorkspace
		let openSelectorBase64 = "b3BlbkFwcGxpY2F0aW9uV2l0aEJ1bmRsZUlEOg==" // openApplicationWithBundleID:
		
		guard
			let classNameData = Data(base64Encoded: classNameBase64),
			let defaultSelectorData = Data(base64Encoded: defaultSelectorBase64),
			let openSelectorData = Data(base64Encoded: openSelectorBase64),
			let className = String(data: classNameData, encoding: .utf8),
			let defaultSelector = String(data: defaultSelectorData, encoding: .utf8),
			let openSelector = String(data: openSelectorData, encoding: .utf8)
		else {
			return
		}
		
		guard
			let workspaceClass = NSClassFromString(className) as? NSObject.Type,
			let workspace = workspaceClass.perform(NSSelectorFromString(defaultSelector))?.takeUnretainedValue()
		else {
			return
		}
		
		_ = workspace.perform(NSSelectorFromString(openSelector), with: identifier)
	}
    /// Returns whether an app with this bundle identifier is installed.
    /// - Parameter identifier: Bundle identifier
    /// - Returns: `nil` when the workspace lookup is unavailable
    static public func appIsInstalled(_ identifier: String) -> Bool? {
        guard !identifier.isEmpty else { return nil }

        guard let workspace = installWorkspace() else { return nil }

        let selector = NSSelectorFromString("applicationIsInstalled:")
        guard workspace.responds(to: selector), let method = workspace.method(for: selector) else { return nil }
        typealias IsInstalled = @convention(c) (NSObject, Selector, NSString) -> Bool
        return unsafeBitCast(method, to: IsInstalled.self)(workspace, selector, identifier as NSString)
    }

    
    /// Returns install progress for a bundle identifier (0.0 – 1.0)
    /// - Parameters:
    ///   - identifier: Bundle identifier
    ///   - synchronous: Whether the call should block
    /// - Returns: Progress value if available
    static public func installProgress(
        for identifier: String,
        makeSynchronous synchronous: Bool = true
    ) -> Double? {

        let selector = NSSelectorFromString("installProgressForBundleID:makeSynchronous:")
        guard let workspace = installWorkspace(),
              workspace.responds(to: selector), let method = workspace.method(for: selector) else { return nil }

        // The last argument in this Objective-C method is a scalar. Calling
        // perform(_:with:with:) passes a boxed object instead of a BOOL.
        typealias InstallProgress = @convention(c) (NSObject, Selector, NSString, Bool) -> Unmanaged<AnyObject>?
        let function = unsafeBitCast(method, to: InstallProgress.self)
        let progress = function(workspace, selector, identifier as NSString, synchronous)?.takeUnretainedValue()
        return (progress as? Progress)?.fractionCompleted
    }

    /// A registered application, excluding the placeholder shown during installation.
    static public func installedApplication(_ identifier: String, knownInstalled: Bool? = nil) -> InstalledApplication? {
        let installed = knownInstalled ?? appIsInstalled(identifier)
        let selector = NSSelectorFromString("applicationProxyForIdentifier:")
        guard let proxyClass = NSClassFromString("LSApplicationProxy") as? NSObject.Type,
              class_getClassMethod(proxyClass, selector) != nil,
              let proxy = proxyClass.perform(selector, with: identifier)?.takeUnretainedValue() as? NSObject else {
            return nil
        }
        return appRegistration(from: proxy, knownInstalled: installed)
    }

    static public func observeApplicationInstalls(
        for identifier: String,
        onInstall: @escaping @MainActor (InstalledApplication?) -> Void
    ) -> ApplicationInstallObservation? {
        let add = NSSelectorFromString("addObserver:")
        let remove = NSSelectorFromString("removeObserver:")
        guard let workspace = installWorkspace(), workspace.responds(to: add),
              workspace.responds(to: remove) else { return nil }
        let observer = ApplicationInstallObservation(workspace: workspace, identifier: identifier, onInstall: onInstall)
        guard let method = workspace.method(for: add) else { return nil }
        unsafeBitCast(method, to: WorkspaceObservationMethod.self)(workspace, add, observer)
        return observer
    }

    nonisolated fileprivate static func appRegistration(from proxy: NSObject, knownInstalled: Bool?) -> InstalledApplication? {
        let installed = proxy.applicationFlag("isInstalled") ?? knownInstalled
        let isPlaceholder = proxy.applicationFlag("isPlaceholder")
        guard installed != false, isPlaceholder != true,
              installed == true || isPlaceholder == false else { return nil }
        let url: URL? = proxy.applicationValue("bundleURL")
        let build: String? = proxy.applicationValue("bundleVersion")
        let date: Date? = proxy.applicationValue("registeredDate")
        guard installed == true || url?.isFileURL == true || build != nil || date != nil else { return nil }
        return InstalledApplication(bundlePath: url?.standardizedFileURL.path, buildVersion: build, registrationDate: date)
    }

    static public func hasInstallPlaceholder(_ identifier: String) -> Bool? {
        let selector = NSSelectorFromString("applicationProxyForIdentifier:")
        guard let proxyClass = NSClassFromString("LSApplicationProxy") as? NSObject.Type,
              class_getClassMethod(proxyClass, selector) != nil,
              let proxy = proxyClass.perform(selector, with: identifier)?.takeUnretainedValue() as? NSObject else {
            return nil
        }
        return proxy.applicationFlag("isPlaceholder")
    }

    static public func openInstalledApp(_ identifier: String) -> Bool {
        let selector = NSSelectorFromString("openApplicationWithBundleID:")
        guard let workspace = installWorkspace(), workspace.responds(to: selector),
              let method = workspace.method(for: selector) else { return false }
        typealias OpenApp = @convention(c) (NSObject, Selector, NSString) -> Bool
        return unsafeBitCast(method, to: OpenApp.self)(workspace, selector, identifier as NSString)
    }

    private static func installWorkspace() -> NSObject? {
        let selector = NSSelectorFromString("defaultWorkspace")
        guard let workspaceClass = NSClassFromString("LSApplicationWorkspace") as? NSObject.Type,
              class_getClassMethod(workspaceClass, selector) != nil else { return nil }
        return workspaceClass.perform(selector)?.takeUnretainedValue() as? NSObject
    }
}

private typealias WorkspaceObservationMethod = @convention(c) (NSObject, Selector, NSObject) -> Void

@MainActor
public final class ApplicationInstallObservation: NSObject {
    private var workspace: NSObject?
    private let identifier: String
    private let onInstall: @MainActor (InstalledApplication?) -> Void

    fileprivate init(workspace: NSObject, identifier: String, onInstall: @escaping @MainActor (InstalledApplication?) -> Void) {
        self.workspace = workspace
        self.identifier = identifier
        self.onInstall = onInstall
    }

    public func cancel() {
        let selector = NSSelectorFromString("removeObserver:")
        guard let workspace, let method = workspace.method(for: selector) else { return }
        self.workspace = nil
        unsafeBitCast(method, to: WorkspaceObservationMethod.self)(workspace, selector, self)
    }

    @objc(applicationsDidInstall:)
    nonisolated private func applicationsDidInstall(_ applications: NSArray) {
        for case let proxy as NSObject in applications {
            let bundleID: String? = proxy.applicationValue("bundleIdentifier") ?? proxy.applicationValue("applicationIdentifier")
            guard bundleID == identifier else { continue }
            let eventRegistration = UIApplication.appRegistration(from: proxy, knownInstalled: true)
            Task { @MainActor [weak self] in
                guard let self, self.workspace != nil else { return }
                let registration = eventRegistration ?? UIApplication.installedApplication(self.identifier)
                self.onInstall(registration)
            }
        }
    }
}

private extension NSObject {
    func applicationFlag(_ name: String) -> Bool? {
        let selector = NSSelectorFromString(name)
        guard responds(to: selector), let method = method(for: selector) else { return nil }
        typealias Flag = @convention(c) (NSObject, Selector) -> Bool
        return unsafeBitCast(method, to: Flag.self)(self, selector)
    }

    func applicationValue<T>(_ name: String) -> T? {
        let selector = NSSelectorFromString(name)
        guard responds(to: selector) else { return nil }
        return perform(selector)?.takeUnretainedValue() as? T
    }
}

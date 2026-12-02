//
//  SigningHandler.swift
//  Feather
//
//  Created by samara on 17.04.2025.
//

import Foundation
import Zsign
import UIKit
import OSLog

final class SigningHandler: NSObject {
	private let _fileManager = FileManager.default
	private let _uuid = UUID().uuidString
	private var _movedAppPath: URL?
	// using uuid string is the best way to find the
	// app we want to sign, it does not matter what
	// type of app it is
	private var _app: AppInfoPresentable
	private var _options: Options
	private let _uniqueWorkDir: URL
	// the options struct is not gonna decode these so
	// we're just going to do this. If appicon is not
	// specified, we're not going to modify the app
	// icon. If the cert pair is not there, fallback
	// to adhoc signing (if the option is on, otherwise
	// throw an error
	var appIcon: UIImage?
	var appCertificate: CertificatePair?
	
    private(set) var preparationTime: TimeInterval = 0
    private(set) var engineTime: TimeInterval = 0
    private(set) var saveTime: TimeInterval = 0

	init(app: AppInfoPresentable, options: Options = OptionsManager.shared.options) {
		self._app = app
		self._options = options
		self._uniqueWorkDir = _fileManager.temporaryDirectory
			.appendingPathComponent("FeatherSigning_\(_uuid)", isDirectory: true)
		super.init()
	}
	
	func copy() async throws {
		guard let appUrl = await MainActor.run(body: { Storage.shared.getAppDirectory(for: _app) }) else {
			throw SigningFileHandlerError.appNotFound
		}

		try _fileManager.createDirectoryIfNeeded(at: _uniqueWorkDir)
		
		let movedAppURL = _uniqueWorkDir.appendingPathComponent(appUrl.lastPathComponent)
		
        try _fileManager.copyAppBundle(at: appUrl, to: movedAppURL)
        _movedAppPath = movedAppURL
	}
	
	func modify() async throws -> Signed {
		guard let movedAppPath = _movedAppPath else {
			throw SigningFileHandlerError.appNotFound
		}
		
        let started = ProcessInfo.processInfo.systemUptime
        let modifiesInfo = _options.fileSharing || _options.itunesFileSharing || _options.proMotion
            || _options.gameMode || _options.ipadFullscreen || _options.removeSupportedDevices
            || _options.removeURLScheme || _options.experiment_supportLiquidGlass || _options.experiment_disableLiquidGlass
            || _options.appAppearance != Options.defaultOptions.appAppearance
            || _options.minimumAppRequirement != Options.defaultOptions.minimumAppRequirement
            || _options.onlyModify || appIcon != nil

        if modifiesInfo {
            try updateInfoPlist(in: movedAppPath)
        } else if !_fileManager.isReadableFile(atPath: movedAppPath.appendingPathComponent("Info.plist").path) {
            throw SigningFileHandlerError.infoPlistNotFound
        }

		if _options.changeLanguageFilesForCustomDisplayName, let name = _options.appName {
			try await _modifyLocalesForName(name, for: movedAppPath)
		}
		
		if _options.removeWatchPlaceholder {
			try await _removePlaceholderWatch(for: movedAppPath)
		}
		
		if !_options.removeFiles.isEmpty {
			try await _removeFiles(for: movedAppPath, from: _options.removeFiles)
		}
		
        try await _removeCodeSignature(for: movedAppPath)
        // Zsign replaces the profile itself when signing a bundle.
        if _options.onlyModify && _options.removeProvisioning {
            try await _removeProvisioning(for: movedAppPath)
        }
		
        // Inject tweaks exactly once. Older builds could run the same pass
        // multiple times, which was slower and could duplicate Mach-O load commands.
        if _options.experiment_replaceSubstrateWithEllekit || !_options.injectionFiles.isEmpty {
            try await _inject(for: movedAppPath, with: _options.injectionFiles, with: _options)
        }
        
        if _options.experiment_supportLiquidGlass {
            try await _locateMachosAndChangeToSDK26(for: movedAppPath)
        }
        
        if #available(iOS 19, *) {
            try await _locateMachosAndFixupArm64eSlice(for: movedAppPath)
        }
		
        let handler = ZsignHandler(appUrl: movedAppPath, options: _options, cert: appCertificate)
        try await handler.disinject()
        let engineStart = ProcessInfo.processInfo.systemUptime
        preparationTime = engineStart - started

		if !_options.onlyModify {
			if _options.doAdhocSigning {
				try await handler.adhocSign()
			} else if appCertificate != nil {
				try await handler.sign()
			} else {
				throw SigningFileHandlerError.missingCertifcate
			}

		}

        let saveStart = ProcessInfo.processInfo.systemUptime
        engineTime = saveStart - engineStart
        try await self.move()
        do {
            let signed = try await self.addToDatabase()
            saveTime = ProcessInfo.processInfo.systemUptime - saveStart
            return signed
        } catch {
            if let destination = try? await _directory() {
                try? _fileManager.removeItem(at: destination)
            }
            throw error
        }
	}
	
	func move() async throws {
		guard let movedAppPath = _movedAppPath else {
			throw SigningFileHandlerError.appNotFound
		}
		
		var destinationURL = try await _directory()
		
		try _fileManager.createDirectoryIfNeeded(at: destinationURL)
		
		destinationURL = destinationURL.appendingPathComponent(movedAppPath.lastPathComponent)
		
		try _fileManager.moveItem(at: movedAppPath, to: destinationURL)
		try? _fileManager.removeItem(at: _uniqueWorkDir)
	}
	
	func addToDatabase() async throws -> Signed {
		let app = try await _directory()
		
		guard let appUrl = _fileManager.getPath(in: app, for: "app") else {
            throw SigningFileHandlerError.appNotFound
		}
		
        let bundle = Bundle(url: appUrl)
        let signed = try await Storage.shared.addSigned(
            uuid: _uuid,
            certificate: _options.doAdhocSigning ? nil : appCertificate,
            appName: bundle?.name,
            appIdentifier: bundle?.bundleIdentifier,
            appVersion: bundle?.version,
            appIcon: bundle?.iconFileName
        )
        Logger.signing.info("[\(self._uuid)] Added to database")
        return signed
	}
	
	private func _directory() async throws -> URL {
		// Documents/App/Signed/\(UUID)
		_fileManager.signed(_uuid)
	}
	
	func clean() async throws {
		try _fileManager.removeFileIfNeeded(at: _uniqueWorkDir)
	}
}

extension SigningHandler {
    private func updateInfoPlist(in app: URL) throws {
        let infoPlistURL = app.appendingPathComponent("Info.plist")

		guard
			let originalInfoDictionary = NSDictionary(contentsOf: infoPlistURL),
			let infoDictionary = originalInfoDictionary.mutableCopy() as? NSMutableDictionary
		else {
			throw SigningFileHandlerError.infoPlistNotFound
		}

        _modifyDict(using: infoDictionary, with: _options)
        if let icon = appIcon {
            try _modifyDict(using: infoDictionary, for: icon, to: app)
        }
        if !originalInfoDictionary.isEqual(infoDictionary) {
            try infoDictionary.write(to: infoPlistURL)
        }

    }

	private func _modifyDict(using infoDictionary: NSMutableDictionary, with options: Options) {
		if options.fileSharing { infoDictionary.setObject(true, forKey: "UISupportsDocumentBrowser" as NSCopying) }
		if options.itunesFileSharing { infoDictionary.setObject(true, forKey: "UIFileSharingEnabled" as NSCopying) }
		if options.proMotion { infoDictionary.setObject(true, forKey: "CADisableMinimumFrameDurationOnPhone" as NSCopying) }
		if options.gameMode { infoDictionary.setObject(true, forKey: "GCSupportsGameMode" as NSCopying)}
		if options.ipadFullscreen { infoDictionary.setObject(true, forKey: "UIRequiresFullScreen" as NSCopying) }
		if options.removeSupportedDevices { infoDictionary.removeObject(forKey: "UISupportedDevices") }
		if options.removeURLScheme { infoDictionary.removeObject(forKey: "CFBundleURLTypes") }
		if options.experiment_supportLiquidGlass {infoDictionary.removeObject(forKey: "UIDesignRequiresCompatibility") }
		if options.experiment_disableLiquidGlass { infoDictionary.setObject(true, forKey: "UIDesignRequiresCompatibility" as NSCopying) }	
		
		// these are for picker arrays, we check if the default option is named "Default" before applying
		if options.appAppearance != Options.defaultOptions.appAppearance {
			infoDictionary.setObject(options.appAppearance, forKey: "UIUserInterfaceStyle" as NSCopying)
		}
		if options.minimumAppRequirement != Options.defaultOptions.minimumAppRequirement {
			infoDictionary.setObject(options.minimumAppRequirement, forKey: "MinimumOSVersion" as NSCopying)
		}
		
		// this is because only zsign modified these
		if options.onlyModify {
			if let customIdentifier = options.appIdentifier {
				infoDictionary.setObject(customIdentifier, forKey: "CFBundleIdentifier" as NSCopying)
			}
			if let customName = options.appName {
				infoDictionary.setObject(customName, forKey: "CFBundleDisplayName" as NSCopying)
				infoDictionary.setObject(customName, forKey: "CFBundleName" as NSCopying)
			}
			if let customVersion = options.appVersion {
				infoDictionary.setObject(customVersion, forKey: "CFBundleShortVersionString" as NSCopying)
				infoDictionary.setObject(customVersion, forKey: "CFBundleVersion" as NSCopying)
			}
		}
		

	}
	
	private func _modifyDict(using infoDictionary: NSMutableDictionary, for image: UIImage, to app: URL) throws {
		let imageSizes = [
			(width: 120, height: 120, name: "FRIcon60x60@2x.png"),
			(width: 152, height: 152, name: "FRIcon76x76@2x~ipad.png")
		]
		
		for imageSize in imageSizes {
			let resizedImage = image.resize(imageSize.width, imageSize.height)
			let imageData = resizedImage.pngData()
			let fileURL = app.appendingPathComponent(imageSize.name)
			
			try imageData?.write(to: fileURL)
		}
		
		let cfBundleIcons: [String: Any] = [
			"CFBundlePrimaryIcon": [
				"CFBundleIconFiles": ["FRIcon60x60"],
				"CFBundleIconName": "FRIcon"
			]
		]
		
		let cfBundleIconsIpad: [String: Any] = [
			"CFBundlePrimaryIcon": [
				"CFBundleIconFiles": ["FRIcon60x60", "FRIcon76x76"],
				"CFBundleIconName": "FRIcon"
			]
		]
		
		infoDictionary["CFBundleIcons"] = cfBundleIcons
		infoDictionary["CFBundleIcons~ipad"] = cfBundleIconsIpad
		

	}
	
	private func _removePlaceholderWatch(for app: URL) async throws {
		let path = app.appendingPathComponent("com.apple.WatchPlaceholder")
		try _fileManager.removeFileIfNeeded(at: path)
	}
	
	private func _removeFiles(for app: URL, from appendingComponent: [String]) async throws {
		let filesToRemove = appendingComponent.map {
			app.appendingPathComponent($0)
		}
		
		for url in filesToRemove {
			try _fileManager.removeFileIfNeeded(at: url)
		}
	}
	
	private func _modifyLocalesForName(_ name: String, for app: URL) async throws {
		let localizationBundles = try _fileManager
			.contentsOfDirectory(at: app, includingPropertiesForKeys: nil)
			.filter { $0.pathExtension == "lproj" }
		
		localizationBundles.forEach { bundleURL in
			let plistURL = bundleURL.appendingPathComponent("InfoPlist.strings")
			
			guard
				_fileManager.fileExists(atPath: plistURL.path),
				let dictionary = NSMutableDictionary(contentsOf: plistURL)
			else {
				return
			}
			
            guard dictionary["CFBundleDisplayName"] as? String != name else { return }
			dictionary["CFBundleDisplayName"] = name
			dictionary.write(toFile: plistURL.path, atomically: true)
		}
	}
    
    private func _removeCodeSignature(for app: URL) async throws {
        let provisioningFilePath = app.appendingPathComponent("_CodeSignature")
        try _fileManager.removeFileIfNeeded(at: provisioningFilePath)
    }
	
	private func _removeProvisioning(for app: URL) async throws {
		let provisioningFilePath = app.appendingPathComponent("embedded.mobileprovision")
		try _fileManager.removeFileIfNeeded(at: provisioningFilePath)
	}
	
	private func _inject(for app: URL, with tweaks: [URL], with options: Options) async throws {
		let handler = TweakHandler(app: app, with: tweaks, options: options)
		do {
			try await handler.getInputFiles()
		} catch {
			throw error
		}
	}
    private func _locateMachosAndChangeToSDK26(for app: URL) async throws {
        if let url = Bundle(url: app)?.executableURL {
            LCPatchMachOForSDK26(app.appendingPathComponent(url.relativePath).relativePath)
        }
    }
    
    @available(iOS 19, *)
    private func _locateMachosAndFixupArm64eSlice(for app: URL) async throws {
        let machoFiles = _enumerateFiles(at: app) {
            $0.hasSuffix(".dylib") || $0.hasSuffix(".framework")
        }
        
        for fileURL in machoFiles {
            switch fileURL.pathExtension {
            case "dylib":
                LCPatchMachOFixupARM64eSlice(fileURL.path)
            case "framework":
                if
                    let bundle = Bundle(url: fileURL),
                    let execURL = bundle.executableURL
                {
                    LCPatchMachOFixupARM64eSlice(execURL.path)
                }
            default:
                continue
            }
        }
    }
    
    private func _enumerateFiles(at base: URL, where predicate: (String) -> Bool) -> [URL] {
        guard let fileEnum = _fileManager.enumerator(atPath: base.path) else {
            return []
        }
        
        var results: [URL] = []
        
        while let file = fileEnum.nextObject() as? String {
            if predicate(file) {
                results.append(base.appendingPathComponent(file))
            }
        }
        
        return results
    }
}

enum SigningFileHandlerError: Error, LocalizedError {
	case appNotFound
	case infoPlistNotFound
	case missingCertifcate
	case disinjectFailed
	case signFailed
    case provisioningProfileMissing
	
	var errorDescription: String? {
		switch self {
		case .appNotFound:
			return "Unable to locate bundle path."
		case .infoPlistNotFound:
			return "Unable to locate info.plist path."
		case .missingCertifcate:
			return "No certificate was specified."
		case .disinjectFailed:
			return "Removing mach-O load paths failed."
		case .signFailed:
			return "Signing failed."
        case .provisioningProfileMissing:
            return "The signed app is missing the selected provisioning profile. The output was discarded."
		}
	}
}

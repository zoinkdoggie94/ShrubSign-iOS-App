//
//  ZsignHandler.swift
//  Feather
//
//  Created by samara on 17.04.2025.
//

import Foundation
import ZsignSwift
import UIKit

final class ZsignHandler {
	private var _appUrl: URL
	private var _options: Options
	private var _certificate: CertificatePair?
	
	init(
		appUrl: URL,
		options: Options = OptionsManager.shared.options,
		cert: CertificatePair? = nil
	) {
		self._appUrl = appUrl
		self._options = options
		self._certificate = cert
	}
	
	func disinject() async throws {
		guard !_options.disInjectionFiles.isEmpty else {
			return
		}
		
		let bundle = Bundle(url: _appUrl)
		let execPath = _appUrl.appendingPathComponent(bundle?.exec ?? "").relativePath
		
		if !Zsign.removeDylibs(appExecutable: execPath, using: _options.disInjectionFiles) {
			throw SigningFileHandlerError.disinjectFailed
		}
	}
	
	func sign() async throws {
        let credentials = await MainActor.run {
            guard let cert = _certificate,
                  let provision = Storage.shared.getFile(.provision, from: cert),
                  let key = Storage.shared.getFile(.certificate, from: cert) else {
                return nil as (URL, URL, String)?
            }
            return (provision, key, Storage.shared.certificatePassword(for: cert))
        }
        guard let (provision, key, password) = credentials else {
            throw SigningFileHandlerError.missingCertifcate
        }

        let selectedProfile = try Data(contentsOf: provision)
        var signingError: Error?
        var callbackSucceeded: Bool?
        let succeeded = Zsign.sign(
            appPath: _appUrl.relativePath,
            provisionPath: provision.path,
            p12Path: key.path,
            p12Password: password,
            entitlementsPath: _options.appEntitlementsFile?.path ?? "",
            customIdentifier: _options.appIdentifier ?? "",
            customName: _options.appName ?? "",
            customVersion: _options.appVersion ?? "",
            removeProvision: false,
            completion: { success, error in
                callbackSucceeded = success
                signingError = error
            }
        )
        if let signingError { throw signingError }
        guard succeeded, callbackSucceeded != false else { throw SigningFileHandlerError.signFailed }

        let output = _appUrl.appendingPathComponent("embedded.mobileprovision")
        guard !selectedProfile.isEmpty, (try? Data(contentsOf: output)) == selectedProfile else {
            throw SigningFileHandlerError.provisioningProfileMissing
        }
    }
	
	func adhocSign() async throws {
        var signingError: Error?
        var callbackSucceeded: Bool?
        let succeeded = Zsign.sign(
			appPath: _appUrl.relativePath,
			entitlementsPath: _options.appEntitlementsFile?.path ?? "",
			customIdentifier: _options.appIdentifier ?? "",
			customName: _options.appName ?? "",
			customVersion: _options.appVersion ?? "",
			adhoc: true,
            removeProvision: _options.removeProvisioning,
            completion: { success, error in
                callbackSucceeded = success
                signingError = error
            }
        )
        if let signingError { throw signingError }
        guard succeeded, callbackSucceeded != false else { throw SigningFileHandlerError.signFailed }
             
	}
}

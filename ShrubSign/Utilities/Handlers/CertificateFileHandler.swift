//
//  CertificateFileHandler.swift
//  Feather
//
//  Created by samara on 15.04.2025.
//

import Foundation

final class CertificateFileHandler: NSObject {
	private let _fileManager = FileManager.default
	private let _uuid = UUID().uuidString
	
	private let _key: URL
	private let _provision: URL
	private let _keyPassword: String?
	private let _certNickname: String?
	
	private var _certPair: Certificate?
	
	init(
		key: URL,
		provision: URL,
		password: String? = nil,
		nickname: String? = nil
	) {
		self._key = key
		self._provision = provision
		self._keyPassword = password
		self._certNickname = nickname
		
		_certPair = CertificateReader(provision).decoded
		
		super.init()
	}
	
	func copy() async throws {
		guard
			(_certPair != nil)
		else  {
			throw CertificateFileHandlerError.certNotValid
		}
		
		let destinationURL = _fileManager.certificates(_uuid)

		try _fileManager.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        try _fileManager.copyItem(at: _key, to: destinationURL.appendingPathComponent("Certificate.p12"))
        try _fileManager.copyItem(at: _provision, to: destinationURL.appendingPathComponent("Profile.mobileprovision"))
	}
	
    func addToDatabase() async throws {
        try await Storage.shared.addCertificate(
            uuid: _uuid,
            password: _keyPassword,
            nickname: _certNickname,
            ppq: _certPair?.PPQCheck ?? false,
            expiration: _certPair?.ExpirationDate ?? Date()
        )
    }

    func clean() {
        try? _fileManager.removeItem(at: _fileManager.certificates(_uuid))
    }
}

private enum CertificateFileHandlerError: LocalizedError {
    case certNotValid
    var errorDescription: String? { "The provisioning profile could not be read." }
}

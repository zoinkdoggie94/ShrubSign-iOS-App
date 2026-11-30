//
//  Storage+Certificate.swift
//  Feather
//
//  Created by samara on 16.04.2025.
//

import CoreData
import Security
import UIKit.UIImpactFeedbackGenerator
import ZsignSwift

// MARK: - Class extension: certificate
extension Storage {
	@MainActor
	func addCertificate(
		uuid: String,
		password: String? = nil,
		nickname: String? = nil,
		ppq: Bool = false,
		expiration: Date
	) throws {
		let generator = UIImpactFeedbackGenerator(style: .light)
		
        try setCertificatePassword(password ?? "", uuid: uuid)
		let new = CertificatePair(context: context)
		new.uuid = uuid
		new.date = Date()
		new.ppQCheck = ppq
		new.expiration = expiration
		new.nickname = nickname
		
        do {
            try context.save()
        } catch {
            context.delete(new)
            SecItemDelete(certificatePasswordQuery(uuid) as CFDictionary)
            throw error
        }
        generator.impactOccurred()
	}
    
    func revokagedCertificate(for cert: CertificatePair) {
        guard !cert.revoked else { return }
		print("Checking revokage for \(cert.nickname ?? "Unknown")")
        Zsign.checkRevokage(
            provisionPath: Storage.shared.getFile(.provision, from: cert)?.path ?? "",
            p12Path: Storage.shared.getFile(.certificate, from: cert)?.path ?? "",
            p12Password: certificatePassword(for: cert)
        ) { (status, _, _) in
            if status == 1 {
                DispatchQueue.main.async {
                    cert.revoked = true
                    Storage.shared.saveContext()
                }
            }
        }
    }
    
    func getProvisionFileDecoded(for cert: CertificatePair) -> Certificate? {
        guard let url = getFile(.provision, from: cert) else {
            return nil
        }
        
        let read = CertificateReader(url)
        return read.decoded
    }
    
	func deleteCertificate(for cert: CertificatePair) {
		do {
			if cert.p12Data == nil && cert.provisionData == nil {
				if let url = getUuidDirectory(for: cert) {
					try FileManager.default.removeItem(at: url)
				}
			}
            let uuid = cert.uuid
            context.delete(cert)
            try context.save()
            if let uuid { SecItemDelete(certificatePasswordQuery(uuid) as CFDictionary) }
		} catch {
			print(error)
		}
	}
		
	enum FileRequest: String {
		case certificate = "p12"
		case provision = "mobileprovision"
	}
	
	func getFile(_ type: FileRequest, from cert: CertificatePair) -> URL? {
		guard let url = getUuidDirectory(for: cert) else {
			return nil
		}
		
		return FileManager.default.getPath(in: url, for: type.rawValue)
	}
	
	func getUuidDirectory(for cert: CertificatePair) -> URL? {
		guard let uuid = cert.uuid else {
			return nil
		}
		
		return FileManager.default.certificates(uuid)
	}
    func certificatePassword(for cert: CertificatePair) -> String {
        guard let uuid = cert.uuid else { return cert.password ?? "" }
        var query = certificatePasswordQuery(uuid)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
           let data = result as? Data, let password = String(data: data, encoding: .utf8) {
            return password
        }
        return cert.password ?? ""
    }

    @MainActor
    func migrateCertificatePasswords() {
        let request = NSFetchRequest<CertificatePair>(entityName: "CertificatePair")
        request.predicate = NSPredicate(format: "password != nil")
        guard let certificates = try? context.fetch(request) else { return }
        for cert in certificates {
            guard let uuid = cert.uuid, let password = cert.password,
                  (try? setCertificatePassword(password, uuid: uuid)) != nil else { continue }
            cert.password = nil
        }
        if context.hasChanges { saveContext() }
    }

    private func certificatePasswordQuery(_ uuid: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.shrubhub.shrubsign.signing-certificate",
            kSecAttrAccount as String: uuid
        ]
    }

    private func setCertificatePassword(_ password: String, uuid: String) throws {
        let query = certificatePasswordQuery(uuid)
        let data = Data(password.utf8)
        var entry = query
        entry[kSecValueData as String] = data
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        var status = SecItemAdd(entry as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "ShrubSign could not save the certificate password to the Keychain."])
        }
    }

}

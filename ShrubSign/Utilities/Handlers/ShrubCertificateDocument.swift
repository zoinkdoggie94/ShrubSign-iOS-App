import SwiftUI
import UniformTypeIdentifiers

struct ShrubCertificateDocument: FileDocument, Codable {
    static let readableContentTypes: [UTType] = [.shrubSignCertificate]
    private static let maximumSize = 16 * 1024 * 1024

    private let format: String
    private let version: Int
    let name: String
    let certificate: Data
    let provisioningProfile: Data
    let password: String

    init(name: String, certificate: Data, provisioningProfile: Data, password: String) {
        format = "com.shrubhub.shrubsign.certificate"
        version = 1
        self.name = name
        self.certificate = certificate
        self.provisioningProfile = provisioningProfile
        self.password = password
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw DocumentError.invalid }
        self = try Self.decode(data)
    }

    static func read(from url: URL) throws -> Self {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= maximumSize else {
            throw DocumentError.invalid
        }
        return try decode(Data(contentsOf: url))
    }

    private static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumSize,
              let package = try? PropertyListDecoder().decode(Self.self, from: data),
              package.format == "com.shrubhub.shrubsign.certificate", package.version == 1,
              !package.certificate.isEmpty, !package.provisioningProfile.isEmpty else {
            throw DocumentError.invalid
        }
        return package
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(self)
        guard data.count <= Self.maximumSize else { throw DocumentError.invalid }
        return FileWrapper(regularFileWithContents: data)
    }

    var filename: String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters)
        let cleaned = name.components(separatedBy: invalid).joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? "ShrubSign Certificate" : String(cleaned.prefix(100))
    }

    func withSigningFiles<T>(_ work: (URL, URL) async throws -> T) async throws -> T {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: directory) }
        let p12 = directory.appendingPathComponent("Certificate.p12")
        let profile = directory.appendingPathComponent("Profile.mobileprovision")
        try certificate.write(to: p12, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try provisioningProfile.write(to: profile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return try await work(p12, profile)
    }

    private enum DocumentError: LocalizedError {
        case invalid
        var errorDescription: String? { "This file is damaged or uses an unsupported ShrubSign certificate format." }
    }
}

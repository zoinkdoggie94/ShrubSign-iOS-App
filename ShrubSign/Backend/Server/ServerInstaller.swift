//
//  ServerInstaller.swift
//  ShrubSign
//
//  Originally created by samara on 22.08.2024 for feather.
//  ORIGINALLY LICENSED UNDER GPL-3.0, MODIFIED FOR USE FOR SHRUBSIGN
//

import Foundation
import Vapor
import NIOSSL
import Combine
import IDeviceSwift

// MARK: - Class
class ServerInstaller: Identifiable, ObservableObject {
    let id = UUID()

    /// Plain HTTP listener: install page, trust profile, and the local payload
    /// used by Semi Local installs.
    private(set) var port = 0
    private(set) var securePort = 0
    private var _server: Application?
    private var _secureServer: Application?

    var packageUrl: URL?
    let app: AppInfoPresentable
    let viewModel: InstallerStatusViewModel
    var packageIdentity: AppPackageIdentity?
    private(set) var systemInstallURL: URL?
    @MainActor private(set) var activeMode: ShrubInstallMode?

    private struct Attempt {
        let id: UUID
        let package: URL
        var html: String?
        var delivery: PayloadDelivery
        var payloadRequested = false
        var lastPayloadActivity: TimeInterval?
    }
    private let _attemptLock = NSLock()
    private var _attempt: Attempt?
    private var _releaseTask: DispatchWorkItem?
    @MainActor private static var activeInstallers: [UUID: ServerInstaller] = [:]

    // MARK: - Mode
    static var mode: ShrubInstallMode {
        get {
            let raw = UserDefaults.standard.object(forKey: ShrubInstallKey.mode) as? Int
            guard let raw, let mode = ShrubInstallMode(rawValue: raw) else { return .localServer }
            return mode
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: ShrubInstallKey.mode) }
    }

    /// The mode that will actually be used first for the next install.
    static func resolvedMode() -> ShrubInstallMode {
        switch mode {
        case .fullyLocal, .localServer:
            return mode
        case .automatic:
            return .localServer
        }
    }

    /// Kept for callers that still read the raw value.
    static func getServerMethod() -> Int { mode.rawValue }

    static func setServerMethod(_ method: Int) {
        mode = ShrubInstallMode(rawValue: method) ?? .localServer
    }

    static func allowLocalNetworkInstall() -> Bool {
        UserDefaults.standard.bool(forKey: ShrubInstallKey.allowLocalNetwork)
    }

    // MARK: - Lifecycle
    init(app: AppInfoPresentable, viewModel: InstallerStatusViewModel) {
        self.app = app
        self.viewModel = viewModel
    }

    deinit {
        // A request callback can hold the final reference to the installer.
        // Blocking server shutdown must not run on that request's event loop.
        let servers = [_server, _secureServer].compactMap { $0 }
        let directory = packageUrl?.deletingLastPathComponent()
        DispatchQueue.global(qos: .utility).async {
            for server in servers {
                server.server.shutdown()
                server.shutdown()
            }
            if let directory { try? FileManager.default.removeItem(at: directory) }
        }
    }

    private func _startServer(secure: Bool) throws -> (Application, Int) {
        let tls = secure ? try Self.tls() : nil
        if secure, tls == nil { throw ShrubInstallError.secureServerUnavailable }
        let server = Self.setupApp(port: 0, tls: tls, loopbackOnly: secure)
        _configureRoutes(server, secure: secure)
        do {
            try server.server.start()
            guard let port = server.http.server.shared.localAddress?.port, port > 0 else {
                throw ShrubInstallError.localServerUnavailable
            }
            return (server, port)
        } catch {
            server.server.shutdown()
            server.shutdown()
            throw error
        }
    }

    // MARK: - Keep alive
    @MainActor
    func keepServerAliveDuringInstall(for delay: TimeInterval = 900) {
        _releaseTask?.cancel()
        Self.activeInstallers[id] = self
        let installID = id
        let release = DispatchWorkItem {
            Self.activeInstallers.removeValue(forKey: installID)
        }
        _releaseTask = release
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: release)
    }

    @MainActor
    func stopKeepingAlive() {
        _releaseTask?.cancel()
        _releaseTask = nil
        Self.activeInstallers.removeValue(forKey: id)
    }

    @MainActor
    func stopServers() {
        invalidateAttempt()
        stopKeepingAlive()
        let servers = [_server, _secureServer].compactMap { $0 }
        _server = nil
        _secureServer = nil
        port = 0
        securePort = 0
        DispatchQueue.global(qos: .utility).async {
            for server in servers {
                server.server.shutdown()
                server.shutdown()
            }
        }
    }

    // MARK: - Hand-off
    @MainActor
    func prepareInstallHandoff(mode: ShrubInstallMode) async throws -> URL {
        guard let fileURL = packageUrl,
              fileURL.isFileURL,
              FileManager.default.isReadableFile(atPath: fileURL.path) else {
            throw ShrubInstallError.missingPackage
        }
        guard let fileSize = try fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize, fileSize > 0 else {
            throw ShrubInstallError.missingPackage
        }
        let delivery = PayloadDelivery(totalBytes: fileSize)
        guard let bundleID = packageIdentity?.identifier, !bundleID.hasPrefix("com.shrubsign.unknown") else {
            throw ShrubInstallError.missingBundleIdentifier
        }

        activeMode = nil
        systemInstallURL = nil
        let token = UUID()
        _setAttempt(Attempt(id: token, package: fileURL, delivery: delivery))
        let manifest: URL
        switch mode {
        case .fullyLocal:
            manifest = try await _prepareFullyLocal(bundleID: bundleID, token: token)
        case .localServer:
            manifest = try await _prepareLocalServer(bundleID: bundleID, token: token)
        case .automatic:
            do {
                manifest = try await _prepareLocalServer(bundleID: bundleID, token: token)
            } catch {
                try Task.checkCancellation()
                guard PersonalSSL.isTrusted() else { throw error }
                manifest = try await _prepareFullyLocal(bundleID: bundleID, token: token)
            }
        }

        try Task.checkCancellation()
        systemInstallURL = URL(string: Self.iTunesLink(manifest.absoluteString))
        let page = _endpoint("/install", secure: activeMode == .fullyLocal, token: token, host: PersonalSSL.host)
        _setAttempt(Attempt(id: token, package: fileURL, html: _installPage(manifest: manifest, token: token), delivery: delivery))
        return page
    }

    @MainActor
    private func _prepareFullyLocal(bundleID: String, token: UUID) async throws -> URL {
        guard PersonalSSL.hasDeviceLocalIdentity else { throw ShrubInstallError.profileMissing }
        guard PersonalSSL.isTrusted() else { throw ShrubInstallError.trustRequired }
        // The trust profile may have been created or renewed while this installer
        // was open. Load the current identity before each Fully Local hand-off.
        if let server = _secureServer {
            _secureServer = nil
            securePort = 0
            await server.server.shutdown()
            try await server.asyncShutdown()
        }
        try Task.checkCancellation()
        let (server, listenPort) = try _startServer(secure: true)
        _secureServer = server
        securePort = listenPort
        let url = manifestURL(secure: true, token: token)
        try await Self.validateManifest(at: url, expectedBundleID: bundleID,
                                        expectedPayload: payloadURL(secure: true, token: token),
                                        expectedVersion: manifestBuildVersion)
        activeMode = .fullyLocal
        return url
    }

    @MainActor
    private func _prepareLocalServer(bundleID: String, token: UUID) async throws -> URL {
        if _server == nil {
            let (server, listenPort) = try _startServer(secure: false)
            _server = server
            port = listenPort
        }
        let payload = payloadURL(secure: false, token: token)
        let displayName = app.name?.isEmpty == false ? (app.name ?? "ShrubSign App") : "ShrubSign App"
        let version = manifestBuildVersion

        var failures: [String] = []
        for provider in ShrubManifestProviders.all {
            guard let url = provider.manifestURL(
                bundleID: bundleID, name: displayName, version: version, payload: payload, port: port
            ) else { continue }
            do {
                try await Self.validateManifest(at: url, expectedBundleID: bundleID,
                                                expectedPayload: payload, expectedVersion: version)
                activeMode = .localServer
                return url
            } catch {
                try Task.checkCancellation()
                failures.append("\(provider.name): \(error.localizedDescription)")
            }
        }

        throw ShrubInstallError.manifestUnavailable(
            "No online manifest helper returned a usable manifest. " + failures.joined(separator: " · ")
            + " Set up the local trust profile to use Fully Local."
        )
    }

    /// Fetches the manifest exactly the way the system installer will and
    /// verifies that it describes a software package.
    static func validateManifest(
        at url: URL, expectedBundleID: String, expectedPayload: URL, expectedVersion: String
    ) async throws {
        guard url.scheme?.lowercased() == "https" else {
            throw ShrubInstallError.invalidManifest("The manifest URL must use HTTPS.")
        }
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 12

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 12
        configuration.timeoutIntervalForResource = 20
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }

        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, response.url?.scheme?.lowercased() == "https" else {
                throw ShrubInstallError.manifestUnavailable(
                    "\(url.host ?? "The manifest server") must return HTTP 200 over HTTPS (received \(status))."
                )
            }
            let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
            guard
                let dictionary = plist as? [String: Any],
                let items = dictionary["items"] as? [[String: Any]],
                items.count == 1,
                let assets = items[0]["assets"] as? [[String: Any]],
                let package = assets.first(where: { ($0["kind"] as? String) == "software-package" }),
                let address = package["url"] as? String, URL(string: address) == expectedPayload,
                let metadata = items[0]["metadata"] as? [String: Any],
                metadata["bundle-identifier"] as? String == expectedBundleID,
                metadata["kind"] as? String == "software",
                metadata["bundle-version"] as? String == expectedVersion,
                let title = metadata["title"] as? String, !title.isEmpty
            else {
                throw ShrubInstallError.invalidManifest(
                    "\(url.host ?? "The manifest server") did not describe the signed app and its local download URL."
                )
            }
        } catch let error as ShrubInstallError {
            throw error
        } catch {
            throw ShrubInstallError.manifestUnavailable(
                "\(url.host ?? "The manifest server"): \(error.localizedDescription)"
            )
        }
    }

    // MARK: - Routes
    func invalidateAttempt() {
        _setAttempt(nil)
        systemInstallURL = nil
    }

    var hasPayloadRequest: Bool {
        _attemptLock.lock()
        defer { _attemptLock.unlock() }
        return _attempt?.payloadRequested == true
    }

    var lastPayloadActivity: TimeInterval? {
        _attemptLock.lock()
        defer { _attemptLock.unlock() }
        return _attempt?.lastPayloadActivity
    }

    var payloadDelivery: PayloadDelivery? {
        _attemptLock.lock()
        defer { _attemptLock.unlock() }
        return _attempt?.delivery
    }

    private func _setAttempt(_ attempt: Attempt?) {
        _attemptLock.lock()
        defer { _attemptLock.unlock() }
        _attempt = attempt
    }

    private func _currentAttempt(_ token: UUID) -> Attempt? {
        _attemptLock.lock()
        defer { _attemptLock.unlock() }
        guard _attempt?.id == token else { return nil }
        return _attempt
    }

    private func _beginPayloadResponse(_ token: UUID, id: UUID, bytes: Range<Int>) -> Bool {
        _attemptLock.lock()
        defer { _attemptLock.unlock() }
        guard _attempt?.id == token else { return false }
        let isFirst = _attempt?.payloadRequested == false
        _attempt?.payloadRequested = true
        _attempt?.delivery.begin(id, bytes: bytes)
        _attempt?.lastPayloadActivity = ProcessInfo.processInfo.systemUptime
        return isFirst
    }

    private func _recordPayloadWrite(_ token: UUID, id: UUID, count: Int) -> Bool {
        _attemptLock.lock()
        defer { _attemptLock.unlock() }
        guard _attempt?.id == token, _attempt?.delivery.recordWrite(id, count: count) == true else { return false }
        _attempt?.lastPayloadActivity = ProcessInfo.processInfo.systemUptime
        return true
    }

    private func _finishPayloadResponse(_ token: UUID, id: UUID, succeeded: Bool) {
        _attemptLock.lock()
        guard _attempt?.id == token else {
            _attemptLock.unlock()
            return
        }
        let wasComplete = _attempt?.delivery.isComplete == true
        _attempt?.delivery.end(id, succeeded: succeeded)
        let isComplete = _attempt?.delivery.isComplete == true
        _attemptLock.unlock()
        if !wasComplete && isComplete { _updateStatus(.installing, token: token) }
    }

    private func _configureRoutes(_ server: Application, secure: Bool) {
        server.get("*") { [weak self] req in
            guard let self, let rawToken = req.query[String.self, at: "attempt"],
                  let token = UUID(uuidString: rawToken), let attempt = self._currentAttempt(token) else {
                return Response(status: .notFound)
            }

            switch req.url.path {
            case "/manifest.plist" where secure:
                return Response(status: .ok, headers: [
                    "Content-Type": "text/xml",
                    "Cache-Control": "no-store"
                ], body: .init(data: self._manifestData(token: token)))

            case "/payload.ipa" where attempt.html != nil:
                let fileIO = req.fileio
                let response = fileIO.streamFile(at: attempt.package.path)
                if req.method == .GET, response.status == .ok || response.status == .partialContent,
                   let bytes = attempt.delivery.responseBytes(partial: response.status == .partialContent,
                                                              contentRange: response.headers.first(name: .contentRange)) {
                    let responseID = UUID()
                    if self._beginPayloadResponse(token, id: responseID, bytes: bytes) {
                        self._updateStatus(.sendingPayload, token: token)
                    }
                    let path = attempt.package.path
                    response.body = .init(asyncStream: { [weak self] writer in
                        do {
                            let chunks = try await fileIO.readFile(at: path, chunkSize: 256 * 1024,
                                                                   offset: Int64(bytes.lowerBound), byteCount: bytes.count)
                            var written = 0
                            do {
                                for try await chunk in chunks {
                                    let count = chunk.readableBytes
                                    try await writer.write(.buffer(chunk))
                                    guard self?._recordPayloadWrite(token, id: responseID, count: count) == true else {
                                        throw CancellationError()
                                    }
                                    written += count
                                }
                            } catch {
                                try? await chunks.closeHandle()
                                throw error
                            }
                            guard written == bytes.count else { throw Abort(.internalServerError) }
                            try await writer.write(.end)
                            self?._finishPayloadResponse(token, id: responseID, succeeded: true)
                        } catch {
                            self?._finishPayloadResponse(token, id: responseID, succeeded: false)
                            try? await writer.write(.error(error))
                        }
                    }, count: bytes.count, byteBufferAllocator: req.byteBufferAllocator)
                }
                response.headers.replaceOrAdd(name: .cacheControl, value: "no-store")
                return response

            case "/install":
                guard let html = attempt.html else { return Response(status: .notFound) }
                return Response(status: .ok, headers: [
                    "Content-Type": "text/html; charset=utf-8",
                    "Cache-Control": "no-store",
                    "Referrer-Policy": "no-referrer"
                ], body: .init(string: html))

            case "/install-status":
                return Response(status: .ok, headers: [
                    "Content-Type": "text/plain; charset=utf-8",
                    "Cache-Control": "no-store"
                ], body: .init(string: attempt.payloadRequested ? "fetching" : "waiting"))

            default:
                return Response(status: .notFound)
            }
        }
    }

    private func _updateStatus(_ newStatus: InstallerStatusViewModel.InstallerStatus, token: UUID) {
        DispatchQueue.main.async {
            guard self._currentAttempt(token) != nil else { return }
            switch self.viewModel.status {
            case .completed, .broken:
                return
            case .installing:
                // A subsequent range request must not move the UI backwards.
                return
            default:
                self.viewModel.status = newStatus
            }
        }
    }
}

//
//  InstallPreviewView.swift
//  ShrubSign
//
//  Created by samara on 22.04.2025 for Feather.
//

import SwiftUI
import NimbleViews
import NimbleExtensions
import IDeviceSwift

struct InstallPreviewView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicType
    @AppStorage("Feather.useShareSheetForArchiving") private var useShareSheet = false

    @StateObject private var viewModel: InstallerStatusViewModel
    @StateObject private var installer: ServerInstaller
    @State private var mode = ServerInstaller.mode
    @State private var stage: Stage = .packaging
    @State private var recordID: UUID?
    @State private var preparation: Task<Void, Never>?
    @State private var progressTask: Task<Void, Never>?
    @State private var watchdog: Task<Void, Never>?
    @State private var wasInstalled: Bool?
    @State private var previousRegistration: InstalledApplication?
    @State private var installObservation: ApplicationInstallObservation?
    @State private var handoffDate: Date?
    @State private var lastProgressAt: TimeInterval?
    @State private var installProgressStale = false
    @State private var verificationDelayed = false
    @State private var payloadRequested = false
    @State private var confirmManualCompletion = false
    @State private var started = false
    @State private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @State private var handedOff = false
    @State private var installPage: URL?
    @State private var showsInstallBrowser = false
    @State private var openingSafari = false
    @State private var profileMessage: String?
    @State private var copiedError = false
    @State private var showErrorDetails = false
    @State private var openingSystemPrompt = false
    @State private var requestedSystemPrompt = false
    @State private var sawRegistrationDisappear = false
    @State private var shareURL: URL?

    let app: AppInfoPresentable
    let isSharing: Bool
    let onFinished: ((Error?) -> Void)?

    private enum Stage {
        case packaging, preparing, waitingForApproval, transferring, installing, completed
        case issue(Error, unconfirmed: Bool)
    }

    private var isServerInstall: Bool { !isSharing && !viewModel.isIDevice }

    init(app: AppInfoPresentable, isSharing: Bool = false, onFinished: ((Error?) -> Void)? = nil) {
        self.app = app
        self.isSharing = isSharing
        self.onFinished = onFinished

        let method = UserDefaults.standard.integer(forKey: "Feather.installationMethod")
        let model = InstallerStatusViewModel(isIdevice: method == 1 && !isSharing)
        _viewModel = StateObject(wrappedValue: model)
        _installer = StateObject(wrappedValue: ServerInstaller(app: app, viewModel: model))
    }

    var body: some View {
        Group {
            if dynamicType.isAccessibilitySize {
                ScrollView { content }
            } else {
                content.fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(idealWidth: 360)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: statusKey)
        .sheet(isPresented: $showsInstallBrowser) {
            if let installPage {
                SafariRepresentableView(url: embeddedInstallPage(installPage)) {
                    showsInstallBrowser = false
                }
                .ignoresSafeArea()
            }
        }
        .onReceive(viewModel.$status, perform: handle)
        .alert("Install details", isPresented: $showErrorDetails) {
            Button(copiedError ? "Copied" : "Copy details") {
                if case .issue(let error, _) = stage {
                    UIPasteboard.general.string = error.localizedDescription
                    copiedError = true
                }
            }
            Button("Close", role: .cancel) {}
        } message: {
            if case .issue(let error, _) = stage { Text(error.localizedDescription) }
        }
        .alert("Mark app installed?", isPresented: $confirmManualCompletion) {
            Button("Mark Installed", action: markInstalledManually)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Open the app from your Home Screen first. Mark it installed here once you’ve verified it opens.")
        }
        .onChange(of: scenePhase) { phase in
            guard phase == .active else { return }
            if case .issue = stage, profileMessage != nil {
                ShrubInstallReadiness.shared.refresh()
                if PersonalSSL.isTrusted() { profileMessage = "Local profile trusted. Tap Try again to continue." }
            } else if handedOff, recordID != nil {
                if !checkInstalled() { updateVerificationStatus() }
            }
        }
        .onAppear {
            guard !started else { return }
            started = true
            start()
        }
        .onDisappear(perform: closeAttempt)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            InstallProgressView(app: app, status: status, detail: detail, progress: progress, tint: tint,
                                showsActivity: showsActivity, onClose: onFinished == nil ? { dismiss() } : nil)
            if case .issue(let error, _) = stage {
                recovery(error)
            } else if case .waitingForApproval = stage, !showsInstallBrowser {
                HStack(spacing: 10) {
                    Button(requestedSystemPrompt ? "Show Install Prompt" : "Install", action: openSystemPrompt)
                        .buttonStyle(.borderedProminent)
                        .disabled(openingSystemPrompt || openingSafari)
                    Menu {
                        Button("Open in Safari", systemImage: "safari", action: openInstallPageInSafari)
                        Button("Open install page here", systemImage: "arrow.up.right.square") {
                            startHandoffBackgroundWork()
                            showsInstallBrowser = true
                        }
                        Button("Start over", systemImage: "arrow.clockwise") { retry() }
                    } label: {
                        Label("More install options", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
                    }
                    .buttonStyle(.bordered)
                }
            } else if case .completed = stage, onFinished == nil {
                HStack(spacing: 10) {
                    Button("Done") { dismiss() }
                        .buttonStyle(.borderedProminent)
                    if let shareURL {
                        ShareLink(item: shareURL)
                            .buttonStyle(.bordered)
                    }
                }
            } else if verificationDelayed {
                Button("Check again") { _ = checkInstalled() }
                    .buttonStyle(.bordered)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statusKey: Int {
        switch stage {
        case .packaging: return 0
        case .preparing: return 1
        case .waitingForApproval: return 2
        case .transferring, .installing: return verificationDelayed ? 7 : installProgressStale ? 4 : 3
        case .completed: return 5
        case .issue: return 6
        }
    }

    private var status: LocalizedStringKey {
        switch stage {
        case .packaging: return "Packaging IPA"
        case .preparing: return "Checking install connection"
        case .waitingForApproval: return "Waiting for iOS approval"
        case .transferring:
            if verificationDelayed { return "Install status unconfirmed" }
            return installProgressStale ? "Checking installation…" : "Sending app to iOS…"
        case .installing:
            if verificationDelayed { return "Install status unconfirmed" }
            return isServerInstall ? "Checking installation…" : "Installing…"
        case .completed: return isSharing ? "Exported" : "Installed"
        case .issue(_, let unconfirmed): return unconfirmed ? "Install unconfirmed" : "Installation failed"
        }
    }

    private var detail: LocalizedStringKey? {
        switch stage {
        case .waitingForApproval: return "Tap Install and confirm the iOS prompt."
        case .transferring, .installing:
            if verificationDelayed { return "The app may already be on your Home Screen." }
            return nil
        default: return nil
        }
    }

    private var progress: Double? {
        switch stage {
        case .packaging: return viewModel.packageProgress
        case .transferring where !isServerInstall: return viewModel.uploadProgress
        case .installing where !installProgressStale && viewModel.installProgress > 0: return min(viewModel.installProgress, 0.99)
        case .completed where !isSharing: return 1
        default: return nil
        }
    }

    private var isInstallUnconfirmed: Bool {
        if case .issue(_, true) = stage { return true }
        return false
    }

    private var showsActivity: Bool {
        switch stage {
        case .completed, .issue: return false
        case .waitingForApproval: return openingSystemPrompt || openingSafari
        default: return !verificationDelayed
        }
    }

    private var tint: Color {
        switch stage {
        case .completed: return .green
        case .issue(_, let unconfirmed): return unconfirmed ? .orange : .red
        default: return verificationDelayed ? .orange : .secondary
        }
    }

    private var alternateMode: ShrubInstallMode {
        let currentMode = installer.activeMode ?? (mode == .automatic ? ServerInstaller.resolvedMode() : mode)
        return currentMode == .fullyLocal ? .localServer : .fullyLocal
    }

    @ViewBuilder
    private func recovery(_ error: Error) -> some View {
        Text(profileMessage ?? error.localizedDescription)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .lineLimit(dynamicType.isAccessibilitySize ? nil : 2)

        HStack(spacing: 10) {
            if isInstallUnconfirmed && payloadRequested {
                Button("Check again") { _ = checkInstalled() }
                    .buttonStyle(.borderedProminent)
            } else if case .selfInstall? = error as? ShrubInstallError {
                EmptyView()
            } else {
                Button("Try again") { retry() }
                    .buttonStyle(.borderedProminent)
            }
            Menu {
                if isInstallUnconfirmed {
                    Button("Try again", systemImage: "arrow.clockwise") { retry() }
                    if payloadRequested {
                        Button("I verified the app opens", systemImage: "checkmark") { confirmManualCompletion = true }
                    }
                }
                if isServerInstall {
                    Button("Try \(alternateMode.title)") {
                        mode = alternateMode
                        retry()
                    }
                    if alternateMode == .fullyLocal || mode == .fullyLocal {
                        Button("Install local trust profile", action: openProfileSetup)
                    }
                }
                Button("Install details", systemImage: "info.circle") { showErrorDetails = true }
                if let onFinished {
                    Button("Skip app") { onFinished(error) }
                }
            } label: {
                Label("More recovery options", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
            }
            .buttonStyle(.bordered)
        }
    }

    private func handle(_ status: InstallerStatusViewModel.InstallerStatus) {
        guard recordID != nil else { return }
        switch status {
        case .sendingPayload, .installing:
            showsInstallBrowser = false
            if case .installing = status {
                stage = .installing
            } else if case .installing = stage {
                return
            } else {
                stage = .transferring
            }
            if isServerInstall {
                if !payloadRequested {
                    payloadRequested = true
                    lastProgressAt = ProcessInfo.processInfo.systemUptime
                }
                if progressTask == nil {
                    installer.keepServerAliveDuringInstall()
                    startWatchdog(seconds: 600, waitingForApproval: false)
                    pollProgress()
                }
            }
        case .completed(let result):
            switch result {
            case .success: finish(nil)
            case .failure(let error): finish(error)
            }
        case .broken(let error):
            finish(error)
        case .none, .ready, .sendingManifest:
            break
        }
    }

    private func start(inSafari: Bool = false) {
        stage = .packaging
        if !isSharing {
            let id = UUID()
            recordID = id
            ShrubSigningCenter.shared.begin(id: id, name: app.name ?? "Unnamed IPA",
                                           bundleID: app.identifier, kind: "Installation")
        }

        if isServerInstall, let identifier = app.identifier, identifier == Bundle.main.bundleIdentifier {
            finish(ShrubInstallError.selfInstall)
            return
        }

        let settings = useShareSheet
        let localInstall = isServerInstall
        preparation = Task { @MainActor in
            do {
                if let file = installer.packageUrl, FileManager.default.isReadableFile(atPath: file.path) {
                    try await install(file, inSafari: inSafari)
                    return
                }
                let packaging = Task.detached(priority: .userInitiated) {
                    let handler = ArchiveHandler(app: app, viewModel: viewModel)
                    do {
                        try Task.checkCancellation()
                        try await handler.move()
                        try Task.checkCancellation()
                        let url = try await handler.archive(forLocalInstall: localInstall)
                        try Task.checkCancellation()
                        if isSharing {
                            let exported = try await handler.moveToArchive(url, shouldOpen: !settings)
                            handler.clean()
                            return (exported, nil as String?)
                        }
                        return (Optional(url), handler.buildVersion)
                    } catch {
                        handler.clean()
                        throw error
                    }
                }
                let package = try await withTaskCancellationHandler {
                    try await packaging.value
                } onCancel: {
                    packaging.cancel()
                }
                if Task.isCancelled {
                    if !isSharing, let file = package.0 {
                        try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                    }
                    return
                }
                guard let file = package.0 else { throw ShrubInstallError.missingPackage }
                if isSharing {
                    if settings { shareURL = file }
                    stage = .completed
                } else {
                    installer.packageUrl = file
                    installer.buildVersion = package.1
                    try await install(file, inSafari: inSafari)
                }
            } catch {
                guard !Task.isCancelled else { return }
                finish(error)
                if viewModel.isIDevice { HeartbeatManager.shared.start(true) }
            }
        }
    }

    @MainActor
    private func install(_ package: URL, inSafari: Bool) async throws {
        if !isServerInstall {
            let proxy = InstallationProxy(viewModel: viewModel)
            let isSelfUpdate = app.identifier.map { $0 == Bundle.main.bundleIdentifier } ?? false
            try await proxy.install(at: package, suspend: isSelfUpdate)
            return
        }

        stage = .preparing
        let page = try await installer.prepareInstallHandoff(mode: mode)
        try Task.checkCancellation()

        handedOff = true
        installPage = page
        stage = .waitingForApproval
        installer.keepServerAliveDuringInstall()
        startWatchdog(seconds: 120, waitingForApproval: true)
        if inSafari { openInstallPageInSafari() }
    }

    private func openSystemPrompt() {
        guard !openingSystemPrompt, case .waitingForApproval = stage,
              let url = installer.systemInstallURL, let recordID else { return }
        openingSystemPrompt = true
        startHandoffBackgroundWork()
        UIApplication.shared.open(url, options: [:]) { opened in
            guard self.recordID == recordID else { return }
            openingSystemPrompt = false
            requestedSystemPrompt = opened
            guard case .waitingForApproval = stage else { return }
            if opened {
                startWatchdog(seconds: 120, waitingForApproval: true)
            } else {
                showsInstallBrowser = true
            }
        }
    }

    private func startHandoffBackgroundWork() {
        if handoffDate == nil, let recordID,
           let bundleID = app.identifier?.trimmingCharacters(in: .whitespacesAndNewlines), !bundleID.isEmpty {
            wasInstalled = UIApplication.appIsInstalled(bundleID)
            previousRegistration = UIApplication.installedApplication(bundleID, knownInstalled: wasInstalled)
            if previousRegistration != nil { wasInstalled = true }
            handoffDate = Date()
            installObservation = UIApplication.observeApplicationInstalls(for: bundleID) { registration in
                guard self.recordID == recordID, payloadRequested || installer.hasPayloadRequest,
                      registration.confirmsInstall(expectedBuild: installer.buildVersion, previous: previousRegistration,
                                                   wasAbsent: false, receivedInstallEvent: true) else { return }
                payloadRequested = true
                finish(nil)
            }
        }
        BackgroundAudioManager.shared.start(installation: installer.id)
        beginBackgroundTask()
    }

    private func embeddedInstallPage(_ page: URL) -> URL {
        var components = URLComponents(url: page, resolvingAgainstBaseURL: false)
        components?.fragment = "in-app"
        return components?.url ?? page
    }

    private func openInstallPageInSafari() {
        guard !openingSafari, case .waitingForApproval = stage, let page = installPage, let recordID else { return }
        openingSafari = true
        startHandoffBackgroundWork()
        UIApplication.shared.open(page, options: [:]) { opened in
            guard self.recordID == recordID else { return }
            openingSafari = false
            guard case .waitingForApproval = stage else { return }
            if opened {
                startWatchdog(seconds: 120, waitingForApproval: true)
            } else {
                handedOff = false
                finish(ShrubInstallError.invalidPage)
            }
        }
    }

    private func openProfileSetup() {
        do {
            let url = try ShrubInstallReadiness.shared.installProfile()
            UIApplication.shared.open(url, options: [:]) { opened in
                profileMessage = opened
                    ? "Install the downloaded profile in Settings, then enable its root in Certificate Trust Settings."
                    : "Safari could not open the profile download."
            }
        } catch {
            profileMessage = error.localizedDescription
        }
    }

    private func retry(inSafari: Bool = false) {
        if let recordID {
            if !isInstallUnconfirmed {
                ShrubSigningCenter.shared.finish(id: recordID, error: ShrubInstallError.installSheetClosed,
                                                 unconfirmed: payloadRequested)
            }
            self.recordID = nil
        }
        stopMonitoring()
        preparation?.cancel()
        preparation = nil
        handedOff = false
        installer.invalidateAttempt()
        profileMessage = nil
        copiedError = false
        payloadRequested = false
        requestedSystemPrompt = false
        sawRegistrationDisappear = false
        installProgressStale = false
        verificationDelayed = false
        handoffDate = nil
        lastProgressAt = nil
        viewModel.installProgress = 0
        viewModel.uploadProgress = 0
        viewModel.status = .none
        start(inSafari: inSafari)
    }

    private func beginBackgroundTask() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "ShrubSignInstall") {
            endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func startWatchdog(seconds: UInt64, waitingForApproval: Bool) {
        watchdog?.cancel()
        watchdog = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
            catch { return }
            if checkInstalled() { return }
            let error: ShrubInstallError = waitingForApproval ? .handoffTimedOut : .completionUnconfirmed
            finish(error, unconfirmed: !waitingForApproval)
        }
    }

    private func pollProgress(registrationOnly: Bool = false) {
        guard let bundleID = app.identifier, !bundleID.isEmpty else { return }
        progressTask = Task { @MainActor in
            let deadline = ProcessInfo.processInfo.systemUptime + 90
            while !Task.isCancelled {
                let now = ProcessInfo.processInfo.systemUptime
                if checkInstalled() { return }
                if !registrationOnly {
                    if scenePhase == .active,
                       let raw = UIApplication.installProgress(for: bundleID, makeSynchronous: false),
                       raw.isFinite, raw > viewModel.installProgress,
                       raw - viewModel.installProgress >= 0.01 || raw >= 1 {
                        viewModel.installProgress = min(raw, 1)
                        lastProgressAt = now
                    }
                    updateVerificationStatus()
                }
                if registrationOnly && now >= deadline { return }
                let interval: UInt64 = registrationOnly || verificationDelayed || scenePhase != .active ? 4 : 1
                do { try await Task.sleep(nanoseconds: interval * 1_000_000_000) }
                catch { return }
            }
        }
    }

    private func updateVerificationStatus() {
        guard let activity = lastProgressAt else { return }
        let latest = max(activity, installer.lastPayloadActivity ?? activity)
        let idleTime = ProcessInfo.processInfo.systemUptime - latest
        let stale = idleTime >= 5
        let delayed = idleTime >= 15
        if installProgressStale != stale { installProgressStale = stale }
        if verificationDelayed != delayed { verificationDelayed = delayed }
    }

    @discardableResult
    private func checkInstalled() -> Bool {
        guard recordID != nil, payloadRequested || installer.hasPayloadRequest,
              let bundleID = app.identifier?.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        payloadRequested = true

        let installed = UIApplication.appIsInstalled(bundleID)
        let registered = UIApplication.installedApplication(bundleID, knownInstalled: installed)
        if wasInstalled == true && installed == false && registered == nil {
            sawRegistrationDisappear = true
        }
        guard let registered,
              registered.confirmsInstall(expectedBuild: installer.buildVersion,
                                         previous: previousRegistration, wasAbsent: wasInstalled == false,
                                         registrationReappeared: sawRegistrationDisappear,
                                         handoffDate: handoffDate) else { return false }

        finish(nil)
        return true
    }

    private func markInstalledManually() {
        guard payloadRequested, installProgressStale || isInstallUnconfirmed else { return }
        finish(nil, verifiedByUser: true)
    }

    private func finish(_ error: Error?, unconfirmed: Bool = false, verifiedByUser: Bool = false) {
        if !isSharing, recordID == nil { return }
        if let recordID {
            ShrubSigningCenter.shared.finish(id: recordID, error: error, unconfirmed: unconfirmed,
                                              verifiedByUser: verifiedByUser)
        }
        if !unconfirmed { recordID = nil }
        stopMonitoring()
        if let error {
            stage = .issue(error, unconfirmed: unconfirmed)
            if unconfirmed && payloadRequested { pollProgress(registrationOnly: true) }
        } else {
            stage = .completed
            if isServerInstall {
                handedOff = false
                installer.stopServers()
            }
            onFinished?(nil)
        }
    }

    private func stopMonitoring() {
        showsInstallBrowser = false
        openingSafari = false
        openingSystemPrompt = false
        installPage = nil
        watchdog?.cancel()
        watchdog = nil
        progressTask?.cancel()
        progressTask = nil
        if recordID == nil {
            installObservation?.cancel()
            installObservation = nil
        }
        endBackgroundTask()
        BackgroundAudioManager.shared.stop(installation: installer.id)
        if handedOff && payloadRequested {
            installer.keepServerAliveDuringInstall(for: 30)
        } else {
            installer.invalidateAttempt()
            installer.stopKeepingAlive()
        }
    }

    private func closeAttempt() {
        preparation?.cancel()
        preparation = nil
        if let recordID {
            if !isInstallUnconfirmed {
                ShrubSigningCenter.shared.finish(id: recordID, error: ShrubInstallError.installSheetClosed, unconfirmed: true)
            }
            self.recordID = nil
        }
        stopMonitoring()
    }
}

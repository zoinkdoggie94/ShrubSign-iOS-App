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
    @State private var sawInstallEvent = false
    @State private var eventRegistration: InstalledApplication?
    @State private var observedBuild: String?
    @State private var verificationReason = "Waiting for iOS to request the IPA."
    @State private var lastManualCheck: Date?
    @State private var lastProgressAt: TimeInterval?
    @State private var installProgressStale = false
    @State private var verificationDelayed = false
    @State private var deliveredBytes = 0
    @State private var streamedBytes = 0
    @State private var packageBytes = 0
    @State private var payloadRequested = false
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
    @State private var sawInstallPlaceholder = false
    @State private var sawSystemProgressComplete = false
    @State private var systemVerified = false
    @State private var probableCompletion = false
    @State private var settlingTracker = InstallationSettlingTracker()
    @State private var reportedOutcome = false
    @State private var deliveryObservedAt: TimeInterval?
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
        .frame(idealWidth: 380)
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
            Button("Copy diagnostics") { copyDiagnostics() }
            Button("Close", role: .cancel) {}
        } message: {
            Text(diagnostics)
        }
        .onChange(of: scenePhase) { phase in
            guard phase == .active else { return }
            if case .issue = stage, profileMessage != nil {
                ShrubInstallReadiness.shared.refresh()
                if PersonalSSL.isTrusted() { profileMessage = "Local profile trusted. Tap Try again to continue." }
            } else if handedOff, recordID != nil {
                updatePayloadDelivery()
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
        VStack(alignment: .leading, spacing: 18) {
            InstallProgressView(app: app, status: status, detail: detail, progress: progress, tint: tint,
                                statusIcon: statusIcon, showsActivity: showsActivity)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: statusIcon)
            HStack(spacing: 10) {
                primaryAction
                Menu {
                    recoveryOptions
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 48, height: 48)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
                }
                .accessibilityLabel("Installation options")
            }
        }
        .tint(.primary)
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var primaryAction: some View {
        switch stage {
        case .waitingForApproval:
            primaryButton(requestedSystemPrompt ? "Show iOS prompt" : "Install", action: openSystemPrompt)
                .disabled(openingSystemPrompt || openingSafari || showsInstallBrowser)
        case .completed:
            if onFinished == nil { primaryButton("Done") { dismiss() } }
        case .issue(let error, let unconfirmed):
            if unconfirmed && payloadRequested {
                if hasDeliveredPayload, onFinished == nil {
                    primaryButton("Done") { dismiss() }
                } else { primaryButton("Check again", action: checkAgain) }
            } else if case .selfInstall? = error as? ShrubInstallError {
                primaryButton("Close") { dismiss() }
            } else {
                primaryButton("Try again") { retry() }
            }
        default:
            if hasDeliveredPayload && onFinished == nil {
                primaryButton("Done") { dismiss() }
            } else if hasDeliveredPayload || verificationDelayed {
                primaryButton("Check again", action: checkAgain)
            } else if onFinished == nil {
                primaryButton("Close") { dismiss() }
            } else {
                primaryButton("Install details") { showErrorDetails = true }
            }
        }
    }

    private func primaryButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, minHeight: 48)
                .padding(.horizontal, 12)
                .background(Color.primary.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }

    private var hasDeliveredPayload: Bool { packageBytes > 0 && deliveredBytes == packageBytes }

    // Show the timed fallback in the card. Completion checks and history
    // still use the actual iOS result.
    private var showsInstallFallback: Bool {
        guard isServerInstall, hasDeliveredPayload else { return false }
        switch stage {
        case .installing: return verificationDelayed
        case .issue(_, let unconfirmed): return unconfirmed
        default: return false
        }
    }

    private var statusIcon: String {
        if showsInstallFallback { return "clock" }
        switch stage {
        case .packaging: return "shippingbox"
        case .preparing: return "antenna.radiowaves.left.and.right"
        case .waitingForApproval: return "arrow.down.app"
        case .transferring: return installProgressStale ? "clock" : "arrow.down"
        case .installing: return "clock"
        case .completed: return "checkmark"
        case .issue(_, let unconfirmed): return unconfirmed ? "clock" : "exclamationmark"
        }
    }

    private var status: LocalizedStringKey {
        if showsInstallFallback { return "Finalizing installation" }
        switch stage {
        case .packaging: return "Packaging IPA"
        case .preparing: return "Checking install connection"
        case .waitingForApproval: return "Waiting for iOS approval"
        case .transferring:
            return installProgressStale ? "Waiting for iOS…" : "Sending app…"
        case .installing:
            return "Installing…"
        case .completed: return isSharing ? "Exported" : (systemVerified || probableCompletion ? "Installed" : "Installer reported completion")
        case .issue(_, let unconfirmed):
            if unconfirmed { return "Installation result pending" }
            return "Installation failed"
        }
    }

    private var detail: String? {
        if probableCompletion { return nil }
        if lastManualCheck != nil && (hasDeliveredPayload || verificationDelayed || isInstallUnconfirmed) {
            return verificationReason
        }
        if showsInstallFallback { return isInstallUnconfirmed ? "IPA delivered to iOS. Installation status was not reported." : "iOS has the IPA. Checking for a completion signal." }
        switch stage {
        case .waitingForApproval: return "Confirm the system prompt to continue."
        case .transferring: return nil
        case .installing where hasDeliveredPayload:
            return nil
        case .issue(let error, let unconfirmed):
            if unconfirmed && hasDeliveredPayload {
                return "IPA delivered to iOS. Installation status was not reported."
            }
            return profileMessage ?? error.localizedDescription
        default: return nil
        }
    }

    private var progress: Double? {
        if showsInstallFallback { return nil }
        switch stage {
        case .packaging: return viewModel.packageProgress
        case .transferring where !isServerInstall: return viewModel.uploadProgress
        case .transferring:
            if packageBytes > 0 {
                return min(Double(streamedBytes) / Double(packageBytes), 0.99)
            }
            return nil
        case .installing:
            guard viewModel.installProgress > 0, !verificationDelayed else { return nil }
            return min(viewModel.installProgress, 0.99)
        case .completed where systemVerified || probableCompletion || isSharing: return 1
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
        case .installing: return !verificationDelayed
        default: return true
        }
    }

    private var tint: Color {
        if showsInstallFallback { return .secondary }
        switch stage {
        case .completed: return systemVerified || probableCompletion || isSharing ? .green.opacity(0.72) : .secondary
        case .issue(_, false): return .red.opacity(0.8)
        default: return .secondary
        }
    }

    private var alternateMode: ShrubInstallMode {
        let currentMode = installer.activeMode ?? (mode == .automatic ? ServerInstaller.resolvedMode() : mode)
        return currentMode == .fullyLocal ? .localServer : .fullyLocal
    }

    @ViewBuilder
    private var recoveryOptions: some View {
        if case .waitingForApproval = stage {
            Button("Open in Safari", systemImage: "safari", action: openInstallPageInSafari)
            Button("Open install page here", systemImage: "arrow.up.right.square") {
                startHandoffBackgroundWork()
                showsInstallBrowser = true
            }
        }
        if let shareURL, case .completed = stage {
            ShareLink(item: shareURL)
        }
        if hasDeliveredPayload || verificationDelayed || isInstallUnconfirmed {
            Button("Check install status", systemImage: "arrow.clockwise", action: checkAgain)
            if onFinished == nil { Button("Done") { dismiss() } }
        }
        if case .issue(let error, _) = stage {
            if isServerInstall {
                Button("Try \(alternateMode.title)") {
                    mode = alternateMode
                    retry()
                }
                if alternateMode == .fullyLocal || mode == .fullyLocal {
                    Button("Install local trust profile", action: openProfileSetup)
                }
            }
            if onFinished != nil { Button("Skip app") { reportOutcome(error) } }
        }
        Button("Install details", systemImage: "info.circle") { showErrorDetails = true }
        Button(copiedError ? "Copied" : "Copy diagnostics", systemImage: "doc.on.doc", action: copyDiagnostics)
    }

    private var diagnostics: String {
        var fields = [
            "ShrubSign installation",
            "Build \(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown")",
            "Mode \(installer.activeMode?.title ?? mode.title)",
            "Bundle \(installer.packageIdentity?.identifier ?? "unknown")",
            "Expected build \(installer.packageIdentity?.build ?? "unknown")",
            "Observed build \(observedBuild ?? "unavailable")",
            "IPA requested \(payloadRequested || installer.hasPayloadRequest ? "yes" : "no")",
            "IPA streamed \(streamedBytes) / \(packageBytes) bytes",
            "IPA delivered \(deliveredBytes) / \(packageBytes) bytes",
            "Install observer \(installObservation == nil ? "unavailable" : "attached")",
            "Install event received \(sawInstallEvent ? "yes" : "no")",
            "Initially installed \(wasInstalled.map { $0 ? "yes" : "no" } ?? "unknown")",
            "Placeholder observed \(sawInstallPlaceholder ? "yes" : "no")",
            "System progress completed \(sawSystemProgressComplete ? "yes" : "no")",
            verificationReason
        ]
        if case .issue(let error as ShrubInstallError, _) = stage {
            fields.append(String(error.localizedDescription.split(separator: "?", maxSplits: 1).first ?? ""))
        }
        return fields.joined(separator: "\n")
    }

    private func copyDiagnostics() {
        UIPasteboard.general.string = diagnostics
        copiedError = true
    }

    private func checkAgain() {
        lastManualCheck = Date()
        _ = checkInstalled()
    }

    private func handle(_ status: InstallerStatusViewModel.InstallerStatus) {
        guard recordID != nil else { return }
        switch status {
        case .sendingPayload, .installing:
            // A retry/late HTTP callback must not reopen a resolved attempt.
            if case .completed = stage { return }
            if case .issue = stage { return }
            showsInstallBrowser = false
            updatePayloadDelivery()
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
                    verificationReason = "Waiting for a fresh install registration."
                }
                if progressTask == nil {
                    installer.keepServerAliveDuringInstall()
                    startWatchdog(seconds: 600, waitingForApproval: false)
                    pollProgress()
                }
            }
        case .completed(let result):
            switch result {
            case .success:
                if isServerInstall {
                    updatePayloadDelivery()
                    if !checkInstalled(), progressTask == nil { pollProgress() }
                } else { finish(nil) }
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
                        try await handler.move(readIdentity: !isSharing)
                        try Task.checkCancellation()
                        let url = try await handler.archive(forLocalInstall: localInstall)
                        try Task.checkCancellation()
                        if isSharing {
                            let exported = try await handler.moveToArchive(url, shouldOpen: !settings)
                            handler.clean()
                            return (exported, nil as AppPackageIdentity?)
                        }
                        return (Optional(url), handler.identity)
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
                    installer.packageIdentity = package.1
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
            let isSelfUpdate = installer.packageIdentity.map { $0.identifier == Bundle.main.bundleIdentifier } ?? false
            try await proxy.install(at: package, suspend: isSelfUpdate)
            return
        }

        if installer.packageIdentity?.identifier == Bundle.main.bundleIdentifier {
            throw ShrubInstallError.selfInstall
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
        if handoffDate == nil, let recordID, let identity = installer.packageIdentity {
            wasInstalled = UIApplication.appIsInstalled(identity.identifier)
            previousRegistration = UIApplication.installedApplication(identity.identifier, knownInstalled: wasInstalled)
            if previousRegistration != nil { wasInstalled = true }
            handoffDate = Date()
            installObservation = UIApplication.observeApplicationInstalls(for: identity.identifier) { registration in
                guard self.recordID == recordID, payloadRequested || installer.hasPayloadRequest else { return }
                sawInstallEvent = true
                eventRegistration = registration
                _ = checkInstalled()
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
            if !isInstallUnconfirmed && !probableCompletion {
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
        sawInstallPlaceholder = false
        sawSystemProgressComplete = false
        systemVerified = false
        probableCompletion = false
        settlingTracker = InstallationSettlingTracker()
        reportedOutcome = false
        deliveryObservedAt = nil
        wasInstalled = nil
        previousRegistration = nil
        installProgressStale = false
        verificationDelayed = false
        deliveredBytes = 0
        streamedBytes = 0
        packageBytes = 0
        handoffDate = nil
        sawInstallEvent = false
        eventRegistration = nil
        observedBuild = nil
        verificationReason = "Waiting for iOS to request the IPA."
        lastManualCheck = nil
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
        let attemptID = recordID
        watchdog = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: seconds * 1_000_000_000) }
            catch { return }
            guard !Task.isCancelled, let attemptID, recordID == attemptID else { return }
            if checkInstalled() { return }
            let error: ShrubInstallError = waitingForApproval ? .handoffTimedOut : .completionUnconfirmed
            finish(error, unconfirmed: !waitingForApproval)
        }
    }

    private func pollProgress(registrationOnly: Bool = false) {
        guard let bundleID = installer.packageIdentity?.identifier, let attemptID = recordID else { return }
        progressTask?.cancel()
        progressTask = Task { @MainActor in
            var nextSystemCheck: TimeInterval = 0
            let lateCheckDeadline = ProcessInfo.processInfo.systemUptime + 90
            while !Task.isCancelled, recordID == attemptID {
                let now = ProcessInfo.processInfo.systemUptime
                updatePayloadDelivery()

                if now >= nextSystemCheck {
                    var currentSystemProgress: Double?
                    if scenePhase == .active,
                       let raw = UIApplication.installProgress(for: bundleID, makeSynchronous: false),
                       raw.isFinite {
                        currentSystemProgress = raw
                        if hasDeliveredPayload && raw >= 1 { sawSystemProgressComplete = true }
                        if !registrationOnly, raw > viewModel.installProgress,
                           raw - viewModel.installProgress >= 0.01 || raw >= 1 {
                            viewModel.installProgress = min(raw, 1)
                            lastProgressAt = now
                        }
                    }
                    if checkInstalled() { return }
                    if !registrationOnly, let deliveredAt = deliveryObservedAt {
                        let current = UIApplication.installedApplication(bundleID)
                        let mismatch = current?.buildVersion.flatMap { observed in
                            installer.packageIdentity?.build.map {
                                !InstalledApplication.matchesBuild(observed, expected: $0)
                            }
                        } ?? false
                        let estimate = settlingTracker.observe(
                            elapsed: now - deliveredAt, packageBytes: packageBytes,
                            placeholder: UIApplication.hasInstallPlaceholder(bundleID),
                            buildMismatch: mismatch, progress: currentSystemProgress, foreground: scenePhase == .active)
                        switch estimate {
                        case .waiting: break
                        case .probable:
                            probableCompletion = true
                            updateVerificationReason("Estimated completion after complete delivery; iOS did not provide verification.")
                            finish(nil, unconfirmed: true)
                            return
                        case .unconfirmed:
                            updateVerificationReason("iOS still reports incomplete or conflicting installation evidence after the verification deadline.")
                            finish(ShrubInstallError.completionUnconfirmed, unconfirmed: true)
                            return
                        }
                    }
                    if !registrationOnly { updateVerificationStatus() }
                    nextSystemCheck = now + (registrationOnly || verificationDelayed || scenePhase != .active ? 4 : 1)
                }
                if registrationOnly && now >= lateCheckDeadline {
                    installObservation?.cancel()
                    installObservation = nil
                    endBackgroundTask()
                    recordID = nil
                    reportOutcome(ShrubInstallError.completionUnconfirmed)
                    return
                }
                let interval: UInt64 = !hasDeliveredPayload && !verificationDelayed && scenePhase == .active
                    ? 200_000_000 : 1_000_000_000
                do { try await Task.sleep(nanoseconds: interval) }
                catch { return }
            }
        }
    }

    private func updatePayloadDelivery() {
        guard let delivery = installer.payloadDelivery else { return }
        if packageBytes != delivery.totalBytes { packageBytes = delivery.totalBytes }
        let delivered = delivery.deliveredBytes
        let streamed = delivery.streamedBytes
        if deliveredBytes != delivered { deliveredBytes = delivered }
        if streamedBytes != streamed { streamedBytes = streamed }
        if hasDeliveredPayload && deliveryObservedAt == nil {
            deliveryObservedAt = ProcessInfo.processInfo.systemUptime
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
        guard recordID != nil, let identity = installer.packageIdentity else { return false }
        guard payloadRequested || installer.hasPayloadRequest else {
            updateVerificationReason("Waiting for iOS to request the IPA.")
            return false
        }
        payloadRequested = true

        updatePayloadDelivery()
        let installed = UIApplication.appIsInstalled(identity.identifier)
        let current = UIApplication.installedApplication(identity.identifier, knownInstalled: installed)
        let placeholder = UIApplication.hasInstallPlaceholder(identity.identifier)
        if placeholder == true { sawInstallPlaceholder = true }
        if installed == false && current == nil { sawRegistrationDisappear = true }

        // A completed transfer is not a completed installation. Corroborate a
        // placeholder transition with new installation evidence or finished OS progress.
        if InstalledApplication.confirmsPlaceholderTransition(
            deliveryComplete: hasDeliveredPayload, sawPlaceholder: sawInstallPlaceholder,
            placeholder: placeholder, installed: installed, registration: current,
            expectedBuild: identity.build, previouslyInstalled: wasInstalled,
            observedAbsentDuringAttempt: sawRegistrationDisappear,
            systemProgressCompleted: sawSystemProgressComplete
        ) {
            updateVerificationReason("Confirmed by installation placeholder transition and iOS installed state.", build: current?.buildVersion)
            probableCompletion = false
            systemVerified = true
            finish(nil)
            return true
        }
        if let eventRegistration,
           eventRegistration.confirmsInstall(expectedBuild: identity.build, previous: previousRegistration,
                                             wasAbsent: false, receivedInstallEvent: true) {
            updateVerificationReason("Confirmed by the iOS installation event.", build: eventRegistration.buildVersion)
            probableCompletion = false
            systemVerified = true
            finish(nil)
            return true
        }

        guard let current else {
            if InstalledApplication.confirmsInstalledState(
                deliveryComplete: hasDeliveredPayload, previouslyInstalled: wasInstalled,
                observedAbsentDuringAttempt: sawRegistrationDisappear, installed: installed, placeholder: placeholder
            ) {
                updateVerificationReason("iOS reports the app is installed.")
                probableCompletion = false
                systemVerified = true
                finish(nil)
                return true
            }
            if hasDeliveredPayload && sawInstallEvent && eventRegistration == nil && installed == true && placeholder != true {
                updateVerificationReason("Confirmed by the iOS installation event.")
                probableCompletion = false
                systemVerified = true
                finish(nil)
                return true
            }
            updateVerificationReason(sawInstallEvent ? "iOS reported the install. Waiting for its registration."
                                                       : "iOS is not returning a usable app registration.")
            return false
        }
        if let expected = identity.build, let observed = current.buildVersion,
           !InstalledApplication.matchesBuild(observed, expected: expected) {
            updateVerificationReason("iOS still reports a different build.", build: observed)
            return false
        }

        // An event without usable registration is retained. A later snapshot
        // must show the expected build or a fresh registration before it can finish.
        let eventMatches = sawInstallEvent && eventRegistration == nil && placeholder != true
        guard current.confirmsInstall(expectedBuild: identity.build, previous: previousRegistration,
                                      wasAbsent: wasInstalled == false,
                                      registrationReappeared: sawRegistrationDisappear,
                                      handoffDate: handoffDate, receivedInstallEvent: eventMatches) else {
            updateVerificationReason("iOS has not reported a new registration for this attempt.", build: current.buildVersion)
            return false
        }

        updateVerificationReason(eventMatches ? "Confirmed by the install event and app registration."
                                              : "Confirmed by a new iOS app registration.", build: current.buildVersion)
        probableCompletion = false
        systemVerified = true
        finish(nil)
        return true
    }

    private func updateVerificationReason(_ reason: String, build: String? = nil) {
        if verificationReason != reason { verificationReason = reason }
        if observedBuild != build { observedBuild = build }
    }

    private func finish(_ error: Error?, unconfirmed: Bool = false) {
        if !isSharing, recordID == nil { return }
        if error != nil {
            probableCompletion = false
            systemVerified = false
        }
        if let recordID {
            ShrubSigningCenter.shared.finish(id: recordID, error: error, unconfirmed: unconfirmed,
                                              detail: isServerInstall ? verificationReason : nil, systemVerified: systemVerified, probable: probableCompletion)
        }
        if !unconfirmed { recordID = nil }
        stopMonitoring()
        if let error {
            stage = .issue(error, unconfirmed: unconfirmed)
            if unconfirmed && payloadRequested { pollProgress(registrationOnly: true) }
            else { reportOutcome(error) }
        } else {
            stage = .completed
            if unconfirmed {
                if onFinished != nil {
                    // Bulk accepts the same estimated outcome displayed in the card/history.
                    recordID = nil
                    stopMonitoring()
                    reportOutcome(nil)
                } else {
                    pollProgress(registrationOnly: true)
                }
                return
            }
            if isServerInstall {
                handedOff = false
                installer.stopServers()
            }
            reportOutcome(nil)
        }
    }

    private func reportOutcome(_ error: Error?) {
        guard !reportedOutcome else { return }
        reportedOutcome = true
        onFinished?(error)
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
            if !isInstallUnconfirmed && !probableCompletion {
                ShrubSigningCenter.shared.finish(id: recordID,
                    error: hasDeliveredPayload ? nil : ShrubInstallError.installSheetClosed,
                    unconfirmed: true, detail: hasDeliveredPayload ? "IPA sent. iOS did not report installation completion." : nil)
            }
            self.recordID = nil
        }
        stopMonitoring()
    }
}

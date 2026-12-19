import Combine
import os.log
import Sparkle
import SwiftUI

private let logger = Logger(subsystem: "com.linobrowser.lino", category: "UpdateService")

class UpdateService: NSObject, ObservableObject {
    static let shared = UpdateService()
    /// Bypass the quit confirmation dialog when Sparkle terminates Lino to install & relaunch.
    static var isRelaunchingForUpdate = false

    @Published var canCheckForUpdates = false
    @Published var updateProgress: Double = 0.0
    @Published var isCheckingForUpdates = false
    @Published var updateAvailable = false
    @Published var lastCheckResult: String?
    @Published var lastCheckDate: Date?

    private var updater: SPUUpdater?
    private var userDriver: SPUStandardUserDriver?
    private var cancellables = Set<AnyCancellable>()
    private var checkTimeoutWorkItem: DispatchWorkItem?
    private var hasPerformedLaunchCheck = false

    override init() {
        super.init()
        setupUpdater()
    }

    private func setupUpdater() {
        let hostBundle = Bundle.main
        let applicationBundle = hostBundle
        let userDriver = SPUStandardUserDriver(hostBundle: hostBundle, delegate: nil)
        let updater = SPUUpdater(
            hostBundle: hostBundle,
            applicationBundle: applicationBundle,
            userDriver: userDriver,
            delegate: self
        )

        self.updater = updater
        self.userDriver = userDriver

        // Start the updater
        do {
            try updater.start()
            #if DEBUG
                // Avoid nagging Debug builds with Release appcast prompts or overwriting local dev builds.
                updater.automaticallyChecksForUpdates = false
            #else
                updater.automaticallyChecksForUpdates = SettingsStore.shared.autoUpdateEnabled
            #endif
            // Keep downloads/installs user-confirmed via Sparkle's update prompt.
            updater.automaticallyDownloadsUpdates = false
            self.canCheckForUpdates = true
        } catch {
            logger.error("❌ Failed to start updater - Error: \(error.localizedDescription)")
        }

        SettingsStore.shared.$autoUpdateEnabled
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak updater] enabled in
                #if DEBUG
                    _ = enabled
                    updater?.automaticallyChecksForUpdates = false
                #else
                    updater?.automaticallyChecksForUpdates = enabled
                #endif
            }
            .store(in: &cancellables)
    }

    func checkForUpdates() {
        guard let updater, canCheckForUpdates else {
            logger
                .error(
                    "❌ Update checking not available - updater: \(self.updater != nil), canCheck: \(self.canCheckForUpdates)"
                )
            lastCheckResult = L10n.string("Update checking is not available")
            lastCheckDate = Date()
            isCheckingForUpdates = false
            return
        }
        guard updater.canCheckForUpdates else {
            return
        }

        cancelCheckTimeout()
        isCheckingForUpdates = true
        lastCheckResult = L10n.string("Checking for updates...")
        lastCheckDate = Date()

        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.isCheckingForUpdates else { return }
            self.isCheckingForUpdates = false
            self.lastCheckResult = L10n.string("Update check timed out")
            self.lastCheckDate = Date()
        }
        checkTimeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: timeout)

        updater.checkForUpdates()
    }

    func checkForUpdatesOnLaunchIfNeeded() {
        #if DEBUG
            return
        #else
            guard !hasPerformedLaunchCheck, SettingsStore.shared.autoUpdateEnabled else { return }
            hasPerformedLaunchCheck = true
            checkForUpdatesInBackground()
        #endif
    }

    func checkForUpdatesInBackground() {
        guard let updater else { return }
        updater.checkForUpdatesInBackground()
    }

    private func cancelCheckTimeout() {
        checkTimeoutWorkItem?.cancel()
        checkTimeoutWorkItem = nil
    }
}

extension UpdateService: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString

        DispatchQueue.main.async {
            self.cancelCheckTimeout()
            self.updateAvailable = true
            self.isCheckingForUpdates = false
            self.lastCheckResult = L10n.format("Update available: %@", version)
            self.lastCheckDate = Date()
        }
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        logger.info("No update found: \(error.localizedDescription)")
        let currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? L10n.string("unknown")

        DispatchQueue.main.async {
            self.cancelCheckTimeout()
            self.updateAvailable = false
            self.isCheckingForUpdates = false
            self.lastCheckResult = L10n.format("No updates available (current: %@)", currentVersion)
            self.lastCheckDate = Date()
        }
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        DispatchQueue.main.async {
            self.updateProgress = 0.0
        }
    }

    func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
        DispatchQueue.main.async {
            self.updateProgress = 1.0
        }
    }

    func updater(_ updater: SPUUpdater, didExtractUpdate item: SUAppcastItem) {
        // Update extracted, ready for installation
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        Self.isRelaunchingForUpdate = true
    }

    func userDidCancelDownload(_ updater: SPUUpdater) {
        DispatchQueue.main.async {
            self.cancelCheckTimeout()
            Self.isRelaunchingForUpdate = false
            self.isCheckingForUpdates = false
        }
    }

    func updater(_ updater: SPUUpdater, failedToDownloadUpdate item: SUAppcastItem, error: Error) {
        logger.error("❌ Error: \(error.localizedDescription)")
        let version = item.displayVersionString
        logger.error("❌ Item version: \(version)")

        DispatchQueue.main.async {
            self.cancelCheckTimeout()
            Self.isRelaunchingForUpdate = false
            self.isCheckingForUpdates = false
            self.lastCheckResult = L10n.format("Download failed: %@", error.localizedDescription)
            self.lastCheckDate = Date()
        }
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let nsError = error as NSError
        let isNoUpdate = nsError.domain == SUSparkleErrorDomain
            && nsError.code == Int(SUError.noUpdateError.rawValue)
        let isCanceled = nsError.domain == SUSparkleErrorDomain
            && nsError.code == Int(SUError.installationCanceledError.rawValue)

        if !isNoUpdate && !isCanceled {
            logger.error("❌ Update aborted: \(error.localizedDescription)")
        }

        DispatchQueue.main.async {
            self.cancelCheckTimeout()
            Self.isRelaunchingForUpdate = false
            self.isCheckingForUpdates = false
            if !isNoUpdate && !isCanceled {
                self.lastCheckResult = L10n.format("Failed to load appcast: %@", error.localizedDescription)
                self.lastCheckDate = Date()
            }
        }
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        DispatchQueue.main.async {
            self.cancelCheckTimeout()
            if error != nil {
                Self.isRelaunchingForUpdate = false
            }
            self.isCheckingForUpdates = false
        }
    }
}

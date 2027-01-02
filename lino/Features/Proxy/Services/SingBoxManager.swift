import AppKit
import Combine
import Foundation
import Network

@MainActor
final class ProxyRuntimeStatusStore: ObservableObject {
    static let shared = ProxyRuntimeStatusStore()

    @Published private(set) var statuses: [UUID: SpaceProxyRuntimeStatus] = [:]

    func status(for spaceId: UUID) -> SpaceProxyRuntimeStatus {
        statuses[spaceId] ?? .system
    }

    func update(for spaceId: UUID, status: SpaceProxyRuntimeStatus) {
        if statuses[spaceId] != status {
            statuses[spaceId] = status
        }
    }

    func remove(for spaceId: UUID) {
        statuses.removeValue(forKey: spaceId)
    }
}

private final class BoundedStderrCapture {
    private let lock = NSLock()
    private let pipe = Pipe()
    private var buffer = Data()
    private let maxBytes = 4096

    var fileHandleForWriting: FileHandle { pipe.fileHandleForWriting }

    init() {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            self?.append(chunk)
        }
    }

    private func append(_ chunk: Data) {
        lock.lock()
        buffer.append(chunk)
        if buffer.count > maxBytes {
            buffer = buffer.suffix(maxBytes)
        }
        lock.unlock()
    }

    func text() -> String {
        lock.lock()
        let copy = buffer
        lock.unlock()
        return String(data: copy, encoding: .utf8) ?? ""
    }

    func close() {
        pipe.fileHandleForReading.readabilityHandler = nil
        try? pipe.fileHandleForReading.close()
        try? pipe.fileHandleForWriting.close()
    }

    deinit {
        close()
    }
}

final class SingBoxManager {
    static let shared = SingBoxManager()

    private struct RegisteredSpaceRoute {
        let spaceId: UUID
        var port: Int
        var binding: SpaceProxyBinding
        var configFingerprint: Data
        var savedProxies: [SavedProxyProfile]
        var customNodes: [ProxyNode]
        var bypassLocalNetworks: Bool
        var bypassRules: [String]
        var physicalInterface: String?
    }

    private struct SharedDaemon {
        let generation: UInt64
        let process: Process
        let configURL: URL
        let unifiedFingerprint: Data
        let stderrCapture: BoundedStderrCapture
    }

    private let lock = NSLock()
    private let spawnLock = NSRecursiveLock()
    private var registeredSpaces: [UUID: RegisteredSpaceRoute] = [:]
    private var sharedDaemon: SharedDaemon?
    private var nextGeneration: UInt64 = 1
    private var daemonRestartHistory: [CFAbsoluteTime] = []
    private var isTerminatingApp = false
    private var didCleanupOrphans = false
    private var cachedPhysicalInterface: String?
    private var lastNetworkPathSignature: String?
    private var lastNetworkPathStatus: NWPath.Status?
    private var networkReconcileWorkItem: DispatchWorkItem?
    private let spawnQueue = DispatchQueue(label: "com.linobrowser.singbox-spawn", qos: .userInitiated)
    private let pathMonitor = NWPathMonitor()
    private let pathMonitorQueue = DispatchQueue(label: "com.linobrowser.singbox-netmon", qos: .utility)

    /// Number of active Space-proxy `sing-box` daemons currently running (always 0 or 1 in shared multi-inbound mode).
    internal var runningDaemonCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return (sharedDaemon?.process.isRunning == true) ? 1 : 0
    }

    private init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(appWillTerminate),
            name: NSApplication.willTerminateNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let iface = self.activePhysicalInterface()
            // Ignore transient peer-to-peer / virtual interfaces (AirDrop awdl0, llw0, anpi*, ap*, bridge*)
            // so routine Continuity/Wi-Fi handshakes never tear down all active proxy connections.
            let ifaceNames = path.availableInterfaces
                .filter { interface in
                    guard interface.type != .loopback else { return false }
                    let name = interface.name
                    return !name.hasPrefix("awdl")
                        && !name.hasPrefix("llw")
                        && !name.hasPrefix("anpi")
                        && !name.hasPrefix("ap")
                        && !name.hasPrefix("bridge")
                }
                .map(\.name)
                .sorted()
                .joined(separator: ",")
            let signature = "\(path.status)|\(iface ?? "")|\(ifaceNames)"
            self.lock.lock()
            self.cachedPhysicalInterface = iface
            let previousSignature = self.lastNetworkPathSignature
            let previousStatus = self.lastNetworkPathStatus
            self.lastNetworkPathSignature = signature
            self.lastNetworkPathStatus = path.status
            self.lock.unlock()

            // Seed initial state on startup without triggering spurious restarts or GeoIP probes.
            guard let previousSignature, previousSignature != signature else { return }
            guard path.status == .satisfied else { return }

            let recoveredFromOffline = previousStatus != .satisfied
            self.scheduleNetworkReconcile(
                reason: recoveredFromOffline ? "networkRecovered" : "networkChanged",
                forceFlushConnections: true
            )
        }
        pathMonitor.start(queue: pathMonitorQueue)
        spawnQueue.async { [weak self] in
            guard let self else { return }
            let iface = self.activePhysicalInterface()
            self.lock.lock()
            if self.cachedPhysicalInterface == nil {
                self.cachedPhysicalInterface = iface
            }
            self.lock.unlock()
        }
    }

    /// Safely cleans up ONLY truly orphaned sing-box processes (parent PID dead or ppid == 1).
    /// Never kills sing-box processes owned by another live Lino instance (e.g. concurrent Debug/Release/XCTest).
    private func cleanupOrphanedProcessesIfNeeded() {
        lock.lock()
        if didCleanupOrphans {
            lock.unlock()
            return
        }
        didCleanupOrphans = true
        lock.unlock()

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-axo", "pid=,ppid=,args="]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return }
        let outputData = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard let output = String(data: outputData, encoding: .utf8) else { return }

        let myPID = getpid()
        for rawLine in output.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard line.contains("lino-singbox/") else { continue }
            let parts = line.split(maxSplits: 2, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
            guard parts.count == 3,
                  let pid = Int32(parts[0]),
                  let ppid = Int32(parts[1]),
                  pid != myPID
            else { continue }

            let args = String(parts[2])
            var shouldKill = false
            if let range = args.range(of: "lino-singbox/pid-") {
                let tail = args[range.upperBound...]
                if let dash = tail.firstIndex(of: "-"), let ownerPID = Int32(tail[..<dash]) {
                    if ownerPID != myPID {
                        let ownerAlive = (Darwin.kill(ownerPID, 0) == 0) || (errno != ESRCH)
                        shouldKill = !ownerAlive
                    }
                }
            } else if ppid == 1 {
                // Legacy config filename with no live parent process
                shouldKill = true
            }

            if shouldKill {
                Darwin.kill(pid, SIGTERM)
            }
        }
    }

    @objc private func appWillTerminate() {
        lock.lock()
        isTerminatingApp = true
        lock.unlock()
        pathMonitor.cancel()
        stopAll()
    }

    @objc private func systemDidWake() {
        // Delay slightly after macOS wake so Wi-Fi/routing tables settle, then recycle sing-box
        // instances to flush stale upstream QUIC/TCP/TLS/DNS sockets.
        scheduleNetworkReconcile(reason: "wake", delay: 0.6, forceFlushConnections: true)
    }

    private func scheduleNetworkReconcile(
        reason: String,
        delay: TimeInterval = 1.0,
        forceFlushConnections: Bool
    ) {
        pathMonitorQueue.async { [weak self] in
            guard let self else { return }
            self.networkReconcileWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.reconcileRunningInstances(reason: reason, forceFlushConnections: forceFlushConnections)
                DispatchQueue.main.async { SettingsStore.shared.scheduleSystemProxyGeoIPRefresh() }
            }
            self.networkReconcileWorkItem = work
            self.pathMonitorQueue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    private func reconcileRunningInstances(reason: String, forceFlushConnections: Bool = false) {
        spawnQueue.async { [weak self] in
            guard let self else { return }
            self.spawnLock.lock()
            defer { self.spawnLock.unlock() }

            self.lock.lock()
            let snapshot = self.registeredSpaces
            let daemon = self.sharedDaemon
            let terminating = self.isTerminatingApp
            self.lock.unlock()
            guard !terminating, !snapshot.isEmpty else { return }

            let latestCustomNodes = SettingsStore.shared.customProxyNodes
            let latestProxies = SettingsStore.shared.savedProxies
            let bypassLocal = SettingsStore.shared.proxyBypassLocalNetworks
            let bypassRules = SettingsStore.shared.proxyBypassRules
            let currentPhysIface = self.activePhysicalInterface()

            var anyIfaceChanged = false
            var anyPortDown = false
            for (_, route) in snapshot {
                let expectedIface: String?
                if case .direct(let bypass) = route.binding, bypass {
                    expectedIface = currentPhysIface
                } else {
                    expectedIface = nil
                }
                if expectedIface != route.physicalInterface {
                    anyIfaceChanged = true
                }
                if !self.canConnectLoopback(port: route.port) {
                    anyPortDown = true
                }
            }

            let isAlive = daemon?.process.isRunning == true && !anyPortDown
            guard !isAlive || anyIfaceChanged || forceFlushConnections else { return }

            // Refresh per-Space specs and restart the ONE shared sing-box daemon once.
            self.lock.lock()
            for (spaceId, var route) in self.registeredSpaces {
                if case .direct(let bypass) = route.binding, bypass {
                    route.physicalInterface = currentPhysIface
                }
                route.customNodes = latestCustomNodes
                route.savedProxies = latestProxies
                route.bypassLocalNetworks = bypassLocal
                route.bypassRules = bypassRules
                if let fp = try? SingBoxConfigBuilder.buildConfigData(
                    listenPort: 0,
                    binding: route.binding,
                    customNodes: latestCustomNodes,
                    savedProxies: latestProxies,
                    physicalInterface: route.physicalInterface,
                    bypassLocalNetworks: bypassLocal,
                    bypassRules: bypassRules
                ) {
                    route.configFingerprint = fp
                }
                self.registeredSpaces[spaceId] = route
            }
            let updatedSpaceIds = Array(self.registeredSpaces.keys)
            self.lock.unlock()

            let ok = self.rebuildAndRestartSharedDaemonLocked(forceRestart: true)
            for spaceId in updatedSpaceIds {
                self.lock.lock()
                let port = ok ? self.registeredSpaces[spaceId]?.port : nil
                self.lock.unlock()
                self.postRestartNotification(spaceId: spaceId, port: port)
            }
        }
    }

    private func postRestartNotification(spaceId: UUID, port: Int?) {
        var info: [String: Any] = ["spaceId": spaceId]
        if let port {
            info["port"] = port
        }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .singBoxDidRestart, object: nil, userInfo: info)
        }
    }

    var binaryURL: URL? {
        if let url = Bundle.main.url(forResource: "sing-box", withExtension: nil, subdirectory: "bin") {
            return url
        }
        if let url = Bundle.main.url(forResource: "sing-box", withExtension: nil, subdirectory: "Resources/bin") {
            return url
        }
        return Bundle.main.url(forResource: "sing-box", withExtension: nil)
    }

    // MARK: - Single Shared Multi-Inbound Daemon Lifecycle

    func runningPortIfMatching(
        for spaceId: UUID,
        binding: SpaceProxyBinding,
        customNodes: [ProxyNode]? = nil,
        savedProxies: [SavedProxyProfile]? = nil,
        bypassLocalNetworks: Bool? = nil,
        bypassRules: [String]? = nil
    ) -> Int? {
        lock.lock()
        let daemonRunning = sharedDaemon?.process.isRunning == true
        let existing = registeredSpaces[spaceId]
        let cachedIface = cachedPhysicalInterface
        lock.unlock()

        let physicalIface: String?
        if case .direct(let bypass) = binding, bypass {
            physicalIface = cachedIface ?? existing?.physicalInterface
        } else {
            physicalIface = nil
        }

        guard daemonRunning,
              let existing,
              existing.binding == binding,
              existing.physicalInterface == physicalIface
        else {
            return nil
        }

        let resolvedCustomNodes = customNodes ?? SettingsStore.shared.customProxyNodes
        let resolvedSavedProxies = savedProxies ?? existing.savedProxies
        let resolvedBypassLocal = bypassLocalNetworks ?? SettingsStore.shared.proxyBypassLocalNetworks
        let resolvedBypassRules = bypassRules ?? SettingsStore.shared.proxyBypassRules

        // Hot path (every navigation / favicon fetch): same inputs as launch means same config, skip rebuilding JSON.
        if resolvedSavedProxies == existing.savedProxies,
           resolvedBypassLocal == existing.bypassLocalNetworks,
           resolvedBypassRules == existing.bypassRules,
           resolvedCustomNodes == existing.customNodes
        {
            return existing.port
        }

        if let expectedFingerprint = try? SingBoxConfigBuilder.buildConfigData(
            listenPort: 0,
            binding: binding,
            customNodes: resolvedCustomNodes,
            savedProxies: resolvedSavedProxies,
            physicalInterface: physicalIface,
            bypassLocalNetworks: resolvedBypassLocal,
            bypassRules: resolvedBypassRules
        ) {
            guard existing.configFingerprint == expectedFingerprint else {
                return nil
            }
            lock.lock()
            if var current = registeredSpaces[spaceId] {
                current.customNodes = resolvedCustomNodes
                current.savedProxies = resolvedSavedProxies
                registeredSpaces[spaceId] = current
            }
            lock.unlock()
        } else if let savedProxies, existing.savedProxies != savedProxies {
            return nil
        }

        return existing.port
    }

    func latestError(for spaceId: UUID) -> ProxyDiagnosticError? {
        lock.lock()
        let errText = sharedDaemon?.stderrCapture.text() ?? ""
        lock.unlock()
        guard !errText.isEmpty else { return nil }
        return Self.classifyError(urlError: nil, httpStatus: nil, stderr: errText)
    }

    func ensureProxyPortAsync(
        for spaceId: UUID,
        binding: SpaceProxyBinding,
        customNodes: [ProxyNode]? = nil,
        savedProxies: [SavedProxyProfile],
        bypassLocalNetworks: Bool? = nil,
        bypassRules: [String]? = nil,
        completion: @escaping (Int?) -> Void
    ) {
        let resolvedCustomNodes = customNodes ?? SettingsStore.shared.customProxyNodes
        let resolvedBypassLocal = bypassLocalNetworks ?? SettingsStore.shared.proxyBypassLocalNetworks
        let resolvedBypassRules = bypassRules ?? SettingsStore.shared.proxyBypassRules

        if let port = runningPortIfMatching(
            for: spaceId,
            binding: binding,
            customNodes: resolvedCustomNodes,
            savedProxies: savedProxies,
            bypassLocalNetworks: resolvedBypassLocal,
            bypassRules: resolvedBypassRules
        ) {
            completion(port)
            return
        }

        spawnQueue.async { [weak self] in
            let port = self?.ensureProxyPort(
                for: spaceId,
                binding: binding,
                customNodes: resolvedCustomNodes,
                savedProxies: savedProxies,
                bypassLocalNetworks: resolvedBypassLocal,
                bypassRules: resolvedBypassRules
            )
            completion(port)
        }
    }

    func ensureProxyPort(
        for spaceId: UUID,
        binding: SpaceProxyBinding,
        customNodes: [ProxyNode]? = nil,
        savedProxies: [SavedProxyProfile],
        bypassLocalNetworks: Bool? = nil,
        bypassRules: [String]? = nil,
        preferredPort: Int? = nil,
        forceRestart: Bool = false
    ) -> Int? {
        guard binding.requiresSingBox else {
            stopInstance(for: spaceId)
            updateRuntimeStatus(for: spaceId, status: .system)
            return nil
        }

        spawnLock.lock()
        defer { spawnLock.unlock() }

        cleanupOrphanedProcessesIfNeeded()

        let resolvedCustomNodes = customNodes ?? SettingsStore.shared.customProxyNodes
        let resolvedBypassLocal = bypassLocalNetworks ?? SettingsStore.shared.proxyBypassLocalNetworks
        let resolvedBypassRules = bypassRules ?? SettingsStore.shared.proxyBypassRules

        if !forceRestart,
           let existingPort = runningPortIfMatching(
               for: spaceId,
               binding: binding,
               customNodes: resolvedCustomNodes,
               savedProxies: savedProxies,
               bypassLocalNetworks: resolvedBypassLocal,
               bypassRules: resolvedBypassRules
           )
        {
            return existingPort
        }

        guard binaryURL != nil else {
            updateRuntimeStatus(for: spaceId, status: .failed(.missingBinary))
            return nil
        }

        let physicalIface: String?
        if case .direct(let bypass) = binding, bypass {
            physicalIface = activePhysicalInterface()
        } else {
            physicalIface = nil
        }

        let fingerprint: Data
        do {
            fingerprint = try SingBoxConfigBuilder.buildConfigData(
                listenPort: 0,
                binding: binding,
                customNodes: resolvedCustomNodes,
                savedProxies: savedProxies,
                physicalInterface: physicalIface,
                bypassLocalNetworks: resolvedBypassLocal,
                bypassRules: resolvedBypassRules
            )
        } catch {
            updateRuntimeStatus(for: spaceId, status: .failed(.invalidConfig(error.localizedDescription)))
            return nil
        }

        lock.lock()
        let existingPortForSpace = registeredSpaces[spaceId]?.port
        let usedPorts = Set(registeredSpaces.values.filter { $0.spaceId != spaceId }.map(\.port))
        lock.unlock()

        let assignedPort: Int
        if let keep = existingPortForSpace, !usedPorts.contains(keep) {
            assignedPort = keep
        } else if let pref = preferredPort, !usedPorts.contains(pref), let p = allocatePort(preferring: pref) {
            assignedPort = p
        } else if let p = allocatePortAvoiding(usedPorts) {
            assignedPort = p
        } else {
            updateRuntimeStatus(for: spaceId, status: .failed(.unknown(L10n.string("Failed to allocate local proxy port"))))
            return nil
        }

        let route = RegisteredSpaceRoute(
            spaceId: spaceId,
            port: assignedPort,
            binding: binding,
            configFingerprint: fingerprint,
            savedProxies: savedProxies,
            customNodes: resolvedCustomNodes,
            bypassLocalNetworks: resolvedBypassLocal,
            bypassRules: resolvedBypassRules,
            physicalInterface: physicalIface
        )

        lock.lock()
        let previousRoute = registeredSpaces[spaceId]
        registeredSpaces[spaceId] = route
        lock.unlock()

        guard rebuildAndRestartSharedDaemonLocked(
            forceRestart: forceRestart,
            probeSpaceId: spaceId
        ) else {
            lock.lock()
            if let previousRoute {
                registeredSpaces[spaceId] = previousRoute
            } else {
                registeredSpaces.removeValue(forKey: spaceId)
            }
            lock.unlock()
            return nil
        }

        if case .direct(let bypass) = binding {
            if bypass && (physicalIface == nil || physicalIface?.isEmpty == true) {
                updateRuntimeStatus(for: spaceId, status: .failed(.noPhysicalInterface))
            } else {
                updateRuntimeStatus(for: spaceId, status: .direct)
            }
        } else {
            updateRuntimeStatus(for: spaceId, status: .connected(exitIP: nil, countryCode: nil, latencyMs: nil))
        }

        return assignedPort
    }

    /// Rebuilds the single unified multi-inbound config and restarts the ONE shared `sing-box` daemon.
    /// Caller must hold `spawnLock`.
    @discardableResult
    private func rebuildAndRestartSharedDaemonLocked(
        forceRestart: Bool,
        probeSpaceId: UUID? = nil
    ) -> Bool {
        lock.lock()
        let routesSnapshot = Array(registeredSpaces.values)
        let currentDaemon = sharedDaemon
        lock.unlock()

        guard !routesSnapshot.isEmpty else {
            terminateDaemonSyncLocked()
            return true
        }

        guard let binURL = binaryURL else {
            if let probeSpaceId {
                updateRuntimeStatus(for: probeSpaceId, status: .failed(.missingBinary))
            }
            return false
        }

        // Merge customNodes & savedProxies across registered spaces so tests passing explicit arrays
        // alongside live SettingsStore nodes all resolve cleanly in the unified config.
        var customNodesByID: [UUID: ProxyNode] = [:]
        for node in SettingsStore.shared.customProxyNodes { customNodesByID[node.id] = node }
        for route in routesSnapshot {
            for node in route.customNodes { customNodesByID[node.id] = node }
        }
        var savedProxiesByID: [UUID: SavedProxyProfile] = [:]
        for profile in SettingsStore.shared.savedProxies { savedProxiesByID[profile.id] = profile }
        for route in routesSnapshot {
            for profile in route.savedProxies { savedProxiesByID[profile.id] = profile }
        }

        let probeRoute = probeSpaceId.flatMap { id in routesSnapshot.first(where: { $0.spaceId == id }) }
        let bypassLocal = probeRoute?.bypassLocalNetworks ?? SettingsStore.shared.proxyBypassLocalNetworks
        let bypassRules = probeRoute?.bypassRules ?? SettingsStore.shared.proxyBypassRules

        let specs = routesSnapshot.map {
            SingBoxConfigBuilder.SpaceInboundSpec(
                spaceId: $0.spaceId,
                listenPort: $0.port,
                binding: $0.binding,
                physicalInterface: $0.physicalInterface
            )
        }

        let configData: Data
        do {
            configData = try SingBoxConfigBuilder.buildUnifiedConfigData(
                spaces: specs,
                customNodes: Array(customNodesByID.values),
                savedProxies: Array(savedProxiesByID.values),
                bypassLocalNetworks: bypassLocal,
                bypassRules: bypassRules
            )
        } catch {
            if let probeSpaceId {
                updateRuntimeStatus(for: probeSpaceId, status: .failed(.invalidConfig(error.localizedDescription)))
            }
            return false
        }

        if !forceRestart,
           let currentDaemon,
           currentDaemon.process.isRunning,
           currentDaemon.unifiedFingerprint == configData
        {
            return true
        }

        // Terminate previous shared daemon synchronously off-main-thread so its loopback ports
        // are released cleanly before the single replacement daemon binds them.
        terminateDaemonSyncLocked()

        let stderrCapture = BoundedStderrCapture()
        var tempConfigURL: URL?
        do {
            lock.lock()
            let generation = nextGeneration
            nextGeneration += 1
            lock.unlock()

            let configDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("lino-singbox", isDirectory: true)
            try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
            let configURL = configDir.appendingPathComponent("pid-\(getpid())-shared-\(generation).json")
            tempConfigURL = configURL
            try configData.write(to: configURL, options: .atomic)

            let process = Process()
            process.executableURL = binURL
            process.arguments = ["run", "-c", configURL.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = stderrCapture.fileHandleForWriting

            process.terminationHandler = { [weak self] _ in
                self?.handleUnexpectedDaemonTermination(generation: generation)
            }

            try process.run()

            let portToProbe = probeRoute?.port ?? routesSnapshot[0].port
            let isReady = waitForLoopbackPortReady(port: portToProbe, process: process, timeout: 4.0)

            guard isReady, process.isRunning else {
                process.terminationHandler = nil
                if process.isRunning {
                    process.terminate()
                }
                let diag = Self.classifyError(urlError: nil, httpStatus: nil, stderr: stderrCapture.text())
                stderrCapture.close()
                try? FileManager.default.removeItem(at: configURL)
                if let probeSpaceId {
                    updateRuntimeStatus(for: probeSpaceId, status: .failed(diag))
                }
                return false
            }

            lock.lock()
            sharedDaemon = SharedDaemon(
                generation: generation,
                process: process,
                configURL: configURL,
                unifiedFingerprint: configData,
                stderrCapture: stderrCapture
            )
            lock.unlock()
            return true
        } catch {
            stderrCapture.close()
            if let tempConfigURL {
                try? FileManager.default.removeItem(at: tempConfigURL)
            }
            if let probeSpaceId {
                updateRuntimeStatus(for: probeSpaceId, status: .failed(.invalidConfig(error.localizedDescription)))
            }
            return false
        }
    }

    private func terminateDaemonSyncLocked() {
        lock.lock()
        let daemon = sharedDaemon
        sharedDaemon = nil
        lock.unlock()

        guard let daemon else { return }
        daemon.process.terminationHandler = nil
        if daemon.process.isRunning {
            daemon.process.terminate()
            let deadline = CFAbsoluteTimeGetCurrent() + 0.35
            while daemon.process.isRunning && CFAbsoluteTimeGetCurrent() < deadline {
                usleep(10_000)
            }
            if daemon.process.isRunning {
                let pid = daemon.process.processIdentifier
                if pid > 0 {
                    kill(pid, SIGKILL)
                }
            }
        }
        daemon.stderrCapture.close()
        try? FileManager.default.removeItem(at: daemon.configURL)
    }

    private func allocatePortAvoiding(_ excluded: Set<Int>) -> Int? {
        for _ in 0 ..< 16 {
            if let candidate = allocatePort(preferring: nil), !excluded.contains(candidate) {
                return candidate
            }
        }
        return allocatePort(preferring: nil)
    }

    private func updateRuntimeStatus(for spaceId: UUID, status: SpaceProxyRuntimeStatus) {
        Task { @MainActor in
            ProxyRuntimeStatusStore.shared.update(for: spaceId, status: status)
        }
    }

    private func handleUnexpectedDaemonTermination(generation: UInt64) {
        lock.lock()
        guard !isTerminatingApp,
              let current = sharedDaemon,
              current.generation == generation
        else {
            lock.unlock()
            return
        }
        let affectedSpaces = Array(registeredSpaces.keys)
        let now = CFAbsoluteTimeGetCurrent()
        var recent = daemonRestartHistory.filter { now - $0 < 60.0 }
        if recent.count >= 5 {
            sharedDaemon = nil
            daemonRestartHistory = recent
            lock.unlock()
            current.stderrCapture.close()
            try? FileManager.default.removeItem(at: current.configURL)
            for sid in affectedSpaces {
                postRestartNotification(spaceId: sid, port: nil)
            }
            return
        }
        recent.append(now)
        daemonRestartHistory = recent
        lock.unlock()

        spawnQueue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.spawnLock.lock()
            defer { self.spawnLock.unlock() }
            self.lock.lock()
            let stillSame = !self.isTerminatingApp && self.sharedDaemon?.generation == generation
            let spaceIds = Array(self.registeredSpaces.keys)
            self.lock.unlock()
            guard stillSame, !spaceIds.isEmpty else { return }

            let ok = self.rebuildAndRestartSharedDaemonLocked(forceRestart: true)
            for sid in spaceIds {
                self.lock.lock()
                let port = ok ? self.registeredSpaces[sid]?.port : nil
                self.lock.unlock()
                self.postRestartNotification(spaceId: sid, port: port)
            }
        }
    }

    private func waitForLoopbackPortReady(port: Int, process: Process, timeout: TimeInterval) -> Bool {
        let deadline = CFAbsoluteTimeGetCurrent() + timeout
        while CFAbsoluteTimeGetCurrent() < deadline {
            if !process.isRunning { return false }
            if canConnectLoopback(port: port) { return true }
            usleep(10_000) // 10ms
        }
        return process.isRunning && canConnectLoopback(port: port)
    }

    private func canConnectLoopback(port: Int) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }

    func stopInstance(for spaceId: UUID) {
        lock.lock()
        let removed = registeredSpaces.removeValue(forKey: spaceId)
        let remainingEmpty = registeredSpaces.isEmpty
        lock.unlock()

        guard removed != nil else { return }

        let performStopOrReconcile = { [weak self] in
            guard let self else { return }
            self.spawnLock.lock()
            defer { self.spawnLock.unlock() }
            self.lock.lock()
            let nowEmpty = self.registeredSpaces.isEmpty
            self.lock.unlock()
            if nowEmpty {
                self.terminateDaemonSyncLocked()
            } else {
                _ = self.rebuildAndRestartSharedDaemonLocked(forceRestart: false)
            }
        }

        if remainingEmpty, !Thread.isMainThread {
            performStopOrReconcile()
        } else if Thread.isMainThread {
            spawnQueue.async(execute: performStopOrReconcile)
        } else {
            performStopOrReconcile()
        }
    }

    func stopAll() {
        lock.lock()
        registeredSpaces.removeAll()
        let daemon = sharedDaemon
        sharedDaemon = nil
        lock.unlock()

        guard let daemon else { return }
        daemon.process.terminationHandler = nil
        if daemon.process.isRunning {
            daemon.process.terminate()
        }
        daemon.stderrCapture.close()
        try? FileManager.default.removeItem(at: daemon.configURL)
    }

    private func waitForLoopbackPortReadyAsync(port: Int, process: Process, timeout: TimeInterval) async -> Bool {
        let deadline = CFAbsoluteTimeGetCurrent() + timeout
        while CFAbsoluteTimeGetCurrent() < deadline {
            if Task.isCancelled || !process.isRunning { return false }
            if canConnectLoopback(port: port) { return true }
            try? await Task.sleep(nanoseconds: 15_000_000) // 15ms
        }
        return !Task.isCancelled && process.isRunning && canConnectLoopback(port: port)
    }

    private func reusableRunningPort(
        for binding: SpaceProxyBinding,
        customNodes: [ProxyNode],
        savedProxies: [SavedProxyProfile]
    ) -> Int? {
        guard let expectedFingerprint = try? SingBoxConfigBuilder.buildConfigData(
            listenPort: 0,
            binding: binding,
            customNodes: customNodes,
            savedProxies: savedProxies,
            physicalInterface: nil,
            bypassLocalNetworks: SettingsStore.shared.proxyBypassLocalNetworks,
            bypassRules: SettingsStore.shared.proxyBypassRules
        ) else {
            return nil
        }

        lock.lock()
        let daemonRunning = sharedDaemon?.process.isRunning == true
        let snapshot = Array(registeredSpaces.values)
        lock.unlock()

        guard daemonRunning else { return nil }
        for route in snapshot where route.configFingerprint == expectedFingerprint {
            if canConnectLoopback(port: route.port) {
                return route.port
            }
        }
        return nil
    }

    // MARK: - Error Classification

    static func classifyError(
        urlError: URLError?,
        httpStatus: Int?,
        stderr: String
    ) -> ProxyDiagnosticError {
        let trimmedStderr = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerStderr = trimmedStderr.lowercased()

        if httpStatus == 407
            || lowerStderr.contains("authentication failed")
            || lowerStderr.contains("auth failed")
            || lowerStderr.contains("407 proxy authentication")
            || lowerStderr.contains("username/password")
            || lowerStderr.contains("no acceptable authentication")
        {
            return .authFailed(extractLastMeaningfulLogLine(trimmedStderr))
        }

        if lowerStderr.contains("decode config")
            || lowerStderr.contains("parse config")
            || lowerStderr.contains("invalid outbound")
            || lowerStderr.contains("unknown outbound")
            || lowerStderr.contains("missing ")
            || lowerStderr.contains("fatal") && (lowerStderr.contains("config") || lowerStderr.contains("json"))
        {
            return .invalidConfig(extractLastMeaningfulLogLine(trimmedStderr) ?? "sing-box config error")
        }

        if let urlError {
            switch urlError.code {
            case .timedOut:
                return .timeout
            case .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
                 .secureConnectionFailed, .clientCertificateRejected:
                return .tlsHandshakeFailed(urlError.localizedDescription)
            case .cannotFindHost, .dnsLookupFailed:
                return .dnsResolutionFailed(urlError.localizedDescription)
            case .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet:
                return .unreachable(extractLastMeaningfulLogLine(trimmedStderr) ?? urlError.localizedDescription)
            default:
                break
            }
        }

        if lowerStderr.contains("x509:") || lowerStderr.contains("tls:") || lowerStderr.contains("certificate") {
            return .tlsHandshakeFailed(extractLastMeaningfulLogLine(trimmedStderr))
        }
        if lowerStderr.contains("no such host") || lowerStderr.contains("lookup ") {
            return .dnsResolutionFailed(extractLastMeaningfulLogLine(trimmedStderr))
        }
        if lowerStderr.contains("i/o timeout") || lowerStderr.contains("context deadline exceeded") {
            return .timeout
        }
        if lowerStderr.contains("connection refused") || lowerStderr.contains("eof") || lowerStderr.contains("reset by peer") {
            return .unreachable(extractLastMeaningfulLogLine(trimmedStderr))
        }

        if let line = extractLastMeaningfulLogLine(trimmedStderr) {
            return .unknown(line)
        }
        if let urlError {
            return .unknown(urlError.localizedDescription)
        }
        return .unknown("")
    }

    private static func extractLastMeaningfulLogLine(_ stderr: String) -> String? {
        let lines = stderr
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let last = lines.last else { return nil }
        // Strip leading timestamp/level noise if present
        let cleaned = last.replacingOccurrences(
            of: #"^(\+\d{4}\s+)?\d{4}-\d{2}-\d{2}\s+\d{2}:\d{2}:\d{2}\s+(FATAL|ERROR|WARN)\[\d+\]\s*"#,
            with: "",
            options: .regularExpression
        )
        let candidate = cleaned.isEmpty ? last : cleaned
        return candidate.count > 160 ? String(candidate.prefix(160)) + "…" : candidate
    }

    // MARK: - Latency & Exit IP Testing

    enum ConnectionProbeEndpoint: CaseIterable {
        case ipWhoIs
        case ipInfo
        case ipSB
        case cloudflareTrace

        var url: URL {
            switch self {
            case .ipWhoIs: return URL(string: "https://ipwho.is/")!
            case .ipInfo: return URL(string: "https://ipinfo.io/json")!
            case .ipSB: return URL(string: "https://api.ip.sb/geoip")!
            case .cloudflareTrace: return URL(string: "https://www.cloudflare.com/cdn-cgi/trace")!
            }
        }
    }

    static func parseConnectionTestResponse(
        endpoint: ConnectionProbeEndpoint,
        data: Data,
        latencyMs: Int
    ) -> ProxyConnectionTestResult? {
        switch endpoint {
        case .ipWhoIs:
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            if let success = json["success"] as? Bool, !success {
                return nil
            }
            guard let ip = json["ip"] as? String, !ip.isEmpty else { return nil }
            let countryCode = json["country_code"] as? String
            let tzDict = json["timezone"] as? [String: Any]
            let timezone = tzDict?["id"] as? String
            return ProxyConnectionTestResult(
                exitIP: ip,
                countryCode: countryCode,
                timezone: timezone,
                latencyMs: latencyMs
            )

        case .ipInfo:
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let ip = json["ip"] as? String, !ip.isEmpty
            else { return nil }
            return ProxyConnectionTestResult(
                exitIP: ip,
                countryCode: json["country"] as? String,
                timezone: json["timezone"] as? String,
                latencyMs: latencyMs
            )

        case .ipSB:
            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let ip = json["ip"] as? String, !ip.isEmpty
            else { return nil }
            return ProxyConnectionTestResult(
                exitIP: ip,
                countryCode: json["country_code"] as? String,
                timezone: json["timezone"] as? String,
                latencyMs: latencyMs
            )

        case .cloudflareTrace:
            guard let text = String(data: data, encoding: .utf8) else { return nil }
            var fields: [String: String] = [:]
            for line in text.split(separator: "\n") {
                let parts = line.split(separator: "=", maxSplits: 1)
                if parts.count == 2 {
                    fields[String(parts[0]).trimmingCharacters(in: .whitespaces)] =
                        String(parts[1]).trimmingCharacters(in: .whitespaces)
                }
            }
            guard let ip = fields["ip"], !ip.isEmpty else { return nil }
            return ProxyConnectionTestResult(
                exitIP: ip,
                countryCode: fields["loc"],
                timezone: nil,
                latencyMs: latencyMs
            )
        }
    }

    /// Clash-compatible lightweight HTTP 204 endpoints (plain HTTP avoids extra TLS RTT inflation).
    static let latencyProbeURLs: [URL] = [
        URL(string: "http://www.gstatic.com/generate_204")!,
        URL(string: "http://cp.cloudflare.com/generate_204")!
    ]

    private enum LatencyProbeOutcome {
        case success(Int)
        case authFailed
        case failed(URLError?, Int?)
    }

    private func probeLatencyVia204(
        session: URLSession,
        perEndpointTimeout: TimeInterval
    ) async -> LatencyProbeOutcome {
        var lastURLError: URLError?
        var lastHTTPStatus: Int?

        for url in Self.latencyProbeURLs {
            if Task.isCancelled { return .failed(URLError(.cancelled), nil) }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: perEndpointTimeout)
            request.httpMethod = "HEAD"
            let start = CFAbsoluteTimeGetCurrent()
            do {
                let (_, response) = try await session.data(for: request)
                if let http = response as? HTTPURLResponse {
                    lastHTTPStatus = http.statusCode
                    if http.statusCode == 407 {
                        return .authFailed
                    }
                    if (200 ..< 400).contains(http.statusCode) {
                        return .success(max(1, Int((CFAbsoluteTimeGetCurrent() - start) * 1000)))
                    }
                }
            } catch let err as URLError {
                lastURLError = err
            } catch {
                continue
            }
        }
        return .failed(lastURLError, lastHTTPStatus)
    }

    private func fetchGeoIPMetadata(
        session: URLSession,
        latencyMs: Int
    ) async -> ProxyConnectionTestResult? {
        // Race GeoIP endpoints concurrently so one rate-limited/hung provider never blocks the others.
        let orderedEndpoints: [ConnectionProbeEndpoint] = [.cloudflareTrace, .ipInfo, .ipSB, .ipWhoIs]
        return await withTaskGroup(of: ProxyConnectionTestResult?.self) { group in
            for endpoint in orderedEndpoints {
                group.addTask {
                    var request = URLRequest(
                        url: endpoint.url,
                        cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                        timeoutInterval: 4.0
                    )
                    request.httpMethod = "GET"
                    guard let (data, response) = try? await session.data(for: request),
                          let http = response as? HTTPURLResponse,
                          (200 ..< 300).contains(http.statusCode)
                    else { return nil }
                    return Self.parseConnectionTestResponse(endpoint: endpoint, data: data, latencyMs: latencyMs)
                }
            }

            for await result in group {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            return nil
        }
    }

    /// Queries sing-box's native Clash API (`GET /proxies/{tag}/delay`) — the exact URLTest engine used by Clash/Mihomo.
    private func clashAPIDelay(
        session: URLSession,
        apiPort: Int,
        tag: String,
        timeoutMs: Int
    ) async -> Int? {
        guard let encodedTag = tag.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else {
            return nil
        }
        let clampedTimeout = max(1000, min(timeoutMs, 10_000))
        for probeURL in Self.latencyProbeURLs {
            if Task.isCancelled { return nil }
            var comps = URLComponents()
            comps.scheme = "http"
            comps.host = "127.0.0.1"
            comps.port = apiPort
            comps.path = "/proxies/\(encodedTag)/delay"
            comps.queryItems = [
                URLQueryItem(name: "url", value: probeURL.absoluteString),
                URLQueryItem(name: "timeout", value: String(clampedTimeout))
            ]
            guard let url = comps.url else { continue }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
            request.timeoutInterval = Double(clampedTimeout) / 1000.0 + 1.5
            if let (data, response) = try? await session.data(for: request),
               let http = response as? HTTPURLResponse,
               (200 ..< 300).contains(http.statusCode),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let delay = json["delay"] as? Int,
               delay > 0
            {
                return delay
            }
        }
        return nil
    }

    /// Tests all given nodes using a SINGLE sing-box process via its native Clash API `/proxies/{tag}/delay`.
    func testBatchLatencies(
        for nodes: [ProxyNode],
        timeoutMs: Int = 5000,
        maxConcurrency: Int = 16,
        onProgress: @escaping @Sendable ([UUID: Int]) async -> Void
    ) async {
        guard !nodes.isEmpty,
              let binURL = binaryURL,
              let apiPort = allocateFreePort()
        else { return }

        let configDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lino-singbox-test", isDirectory: true)
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let configURL = configDir.appendingPathComponent("batch-\(UUID().uuidString).json")

        var tempProcess: Process?
        defer {
            if let p = tempProcess, p.isRunning { p.terminate() }
            try? FileManager.default.removeItem(at: configURL)
        }

        let built: (data: Data, nodeTags: [(UUID, String)])
        do {
            built = try SingBoxConfigBuilder.buildBatchDelayTestConfigData(clashAPIPort: apiPort, nodes: nodes)
            try built.data.write(to: configURL, options: .atomic)

            let process = Process()
            process.executableURL = binURL
            process.arguments = ["run", "-c", configURL.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            tempProcess = process

            guard await waitForLoopbackPortReadyAsync(port: apiPort, process: process, timeout: 5.0) else {
                return
            }
        } catch {
            return
        }

        // Report any nodes that failed outbound config generation immediately as -1.
        let validIDs = Set(built.nodeTags.map(\.0))
        var initialFailed: [UUID: Int] = [:]
        for node in nodes where !validIDs.contains(node.id) {
            initialFailed[node.id] = -1
        }
        if !initialFailed.isEmpty {
            await onProgress(initialFailed)
        }

        let apiConfig = URLSessionConfiguration.ephemeral
        apiConfig.httpMaximumConnectionsPerHost = max(maxConcurrency, 16)
        apiConfig.timeoutIntervalForRequest = Double(timeoutMs) / 1000.0 + 2.0
        apiConfig.timeoutIntervalForResource = Double(timeoutMs) / 1000.0 * 3.0 + 5.0
        let apiSession = URLSession(configuration: apiConfig)
        defer { apiSession.finishTasksAndInvalidate() }

        let pairs = built.nodeTags
        await withTaskGroup(of: (UUID, Int?).self) { group in
            var nextIndex = 0
            let initialCount = min(maxConcurrency, pairs.count)
            while nextIndex < initialCount {
                let (nodeID, tag) = pairs[nextIndex]
                nextIndex += 1
                group.addTask {
                    let ms = await self.clashAPIDelay(session: apiSession, apiPort: apiPort, tag: tag, timeoutMs: timeoutMs)
                    return (nodeID, ms)
                }
            }

            var pending: [UUID: Int] = [:]
            for await (nodeID, ms) in group {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                pending[nodeID] = ms ?? -1
                if pending.count >= maxConcurrency {
                    await onProgress(pending)
                    pending.removeAll()
                }
                if nextIndex < pairs.count, !Task.isCancelled {
                    let (nextID, nextTag) = pairs[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        let ms = await self.clashAPIDelay(session: apiSession, apiPort: apiPort, tag: nextTag, timeoutMs: timeoutMs)
                        return (nextID, ms)
                    }
                }
            }
            if !pending.isEmpty {
                await onProgress(pending)
            }
        }
    }

    func testHTTPSLatency(
        for node: ProxyNode,
        timeout: TimeInterval = 5.0
    ) async -> Int? {
        var resultMs: Int?
        await testBatchLatencies(
            for: [node],
            timeoutMs: Int(min(timeout, 8.0) * 1000),
            maxConcurrency: 1
        ) { batch in
            if let ms = batch[node.id], ms > 0 {
                resultMs = ms
            }
        }
        return resultMs
    }

    func testNodeDetailed(
        _ node: ProxyNode,
        timeout: TimeInterval = 10.0
    ) async -> Swift.Result<ProxyConnectionTestResult, ProxyDiagnosticError> {
        await testConnectionDetailed(
            for: .node(node),
            customNodes: [],
            savedProxies: [],
            timeout: timeout
        )
    }

    func testConnection(
        for binding: SpaceProxyBinding,
        customNodes: [ProxyNode]? = nil,
        savedProxies: [SavedProxyProfile],
        timeout: TimeInterval = 10.0
    ) async -> ProxyConnectionTestResult? {
        switch await testConnectionDetailed(
            for: binding,
            customNodes: customNodes,
            savedProxies: savedProxies,
            timeout: timeout
        ) {
        case .success(let result):
            return result
        case .failure:
            return nil
        }
    }

    func testConnectionDetailed(
        for binding: SpaceProxyBinding,
        customNodes: [ProxyNode]? = nil,
        savedProxies: [SavedProxyProfile],
        timeout: TimeInterval = 10.0
    ) async -> Swift.Result<ProxyConnectionTestResult, ProxyDiagnosticError> {
        let session: URLSession
        var tempProcess: Process?
        var tempConfigURL: URL?
        var tempStderr: BoundedStderrCapture?

        defer {
            if let p = tempProcess, p.isRunning { p.terminate() }
            tempStderr?.close()
            if let u = tempConfigURL { try? FileManager.default.removeItem(at: u) }
        }

        let resolvedCustomNodes = customNodes ?? SettingsStore.shared.customProxyNodes
        var tempClashAPIPort: Int?
        var isDirectBinding = false
        if case .direct = binding { isDirectBinding = true }

        if binding.requiresSingBox {
            let port: Int
            if let existingPort = reusableRunningPort(
                for: binding,
                customNodes: resolvedCustomNodes,
                savedProxies: savedProxies
            ) {
                port = existingPort
            } else {
                guard let binURL = binaryURL else {
                    return .failure(.missingBinary)
                }
                guard let allocatedPort = allocateFreePort() else {
                    return .failure(.unknown(L10n.string("Failed to allocate local proxy port")))
                }
                let clashPort = isDirectBinding ? nil : allocateFreePort()

                let physicalIface: String?
                if case .direct(let bypass) = binding, bypass {
                    physicalIface = activePhysicalInterface()
                    if physicalIface == nil {
                        return .failure(.noPhysicalInterface)
                    }
                } else {
                    physicalIface = nil
                }

                let configDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("lino-singbox-test", isDirectory: true)
                try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
                let configURL = configDir.appendingPathComponent("probe-\(UUID().uuidString).json")
                tempConfigURL = configURL

                let stderrCapture = BoundedStderrCapture()
                tempStderr = stderrCapture

                do {
                    let data = try SingBoxConfigBuilder.buildConfigData(
                        listenPort: allocatedPort,
                        binding: binding,
                        customNodes: resolvedCustomNodes,
                        savedProxies: savedProxies,
                        physicalInterface: physicalIface,
                        bypassLocalNetworks: SettingsStore.shared.proxyBypassLocalNetworks,
                        bypassRules: SettingsStore.shared.proxyBypassRules,
                        clashAPIPort: clashPort
                    )
                    try data.write(to: configURL, options: .atomic)

                    let process = Process()
                    process.executableURL = binURL
                    process.arguments = ["run", "-c", configURL.path]
                    process.standardOutput = FileHandle.nullDevice
                    process.standardError = stderrCapture.fileHandleForWriting
                    try process.run()
                    tempProcess = process

                    guard await waitForLoopbackPortReadyAsync(port: allocatedPort, process: process, timeout: 4.0) else {
                        let diag = Self.classifyError(urlError: nil, httpStatus: nil, stderr: stderrCapture.text())
                        return .failure(diag)
                    }
                    if let clashPort, await waitForLoopbackPortReadyAsync(port: clashPort, process: process, timeout: 1.5) {
                        tempClashAPIPort = clashPort
                    }
                    port = allocatedPort
                } catch {
                    return .failure(.invalidConfig(error.localizedDescription))
                }
            }
            session = makeProxySession(port: port, timeout: min(timeout, 5.0), resourceTimeout: max(timeout, 12.0))
        } else {
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = min(timeout, 5.0)
            cfg.timeoutIntervalForResource = max(timeout, 12.0)
            session = URLSession(configuration: cfg)
        }
        defer { session.finishTasksAndInvalidate() }

        // Step 1: Prefer sing-box's native Clash API `/proxies/proxy/delay` (exact Clash URLTest engine).
        if let clashPort = tempClashAPIPort {
            let apiSession = URLSession(configuration: .ephemeral)
            defer { apiSession.finishTasksAndInvalidate() }
            if let delayMs = await clashAPIDelay(
                session: apiSession,
                apiPort: clashPort,
                tag: "proxy",
                timeoutMs: Int(min(timeout, 5.0) * 1000)
            ) {
                if let geo = await fetchGeoIPMetadata(session: session, latencyMs: delayMs) {
                    return .success(geo)
                }
                return .success(ProxyConnectionTestResult(
                    exitIP: "",
                    countryCode: nil,
                    timezone: nil,
                    latencyMs: delayMs
                ))
            }
        }

        // Fallback for .system / .direct / reused running instances: lightweight HTTP 204 probe.
        switch await probeLatencyVia204(session: session, perEndpointTimeout: min(timeout, 5.0)) {
        case .success(let latencyMs):
            // Step 2: Best-effort GeoIP metadata in parallel; never mark a working node as failed if GeoIP rate-limits.
            if let geo = await fetchGeoIPMetadata(session: session, latencyMs: latencyMs) {
                return .success(geo)
            }
            return .success(ProxyConnectionTestResult(
                exitIP: "",
                countryCode: nil,
                timezone: nil,
                latencyMs: latencyMs
            ))
        case .authFailed:
            return .failure(Self.classifyError(urlError: nil, httpStatus: 407, stderr: tempStderr?.text() ?? ""))
        case .failed(let lastURLError, let lastHTTPStatus):
            let stderrText = tempStderr?.text() ?? ""
            return .failure(Self.classifyError(urlError: lastURLError, httpStatus: lastHTTPStatus, stderr: stderrText))
        }
    }

    // MARK: - Helpers

    private func makeProxySession(port: Int, timeout: TimeInterval, resourceTimeout: TimeInterval? = nil) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = resourceTimeout ?? max(timeout, 10.0)
        if let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) {
            let endpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
            config.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: endpoint)]
        }
        return URLSession(configuration: config)
    }

    func activePhysicalInterface() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var ipv4Candidates: Set<String> = []
        var ipv6Candidates: Set<String> = []
        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp, !isLoopback, let addr = current.pointee.ifa_addr {
                let name = String(cString: current.pointee.ifa_name)
                if name.hasPrefix("en") {
                    let family = Int32(addr.pointee.sa_family)
                    if family == AF_INET {
                        let sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                        let ip = UInt32(bigEndian: sin.sin_addr.s_addr)
                        let firstOctet = (ip >> 24) & 0xFF
                        let secondOctet = (ip >> 16) & 0xFF
                        let isUsableIPv4 = ip != 0
                            && firstOctet != 127
                            && !(firstOctet == 169 && secondOctet == 254)
                        if isUsableIPv4 {
                            ipv4Candidates.insert(name)
                        }
                    } else if family == AF_INET6 {
                        let sin6 = addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                        let bytes = withUnsafeBytes(of: sin6.sin6_addr) { Array($0) }
                        if bytes.count == 16 {
                            let isUnspecified = bytes.allSatisfy { $0 == 0 }
                            let isLoopbackV6 = bytes.prefix(15).allSatisfy { $0 == 0 } && bytes[15] == 1
                            let isLinkLocalV6 = bytes[0] == 0xFE && (bytes[1] & 0xC0) == 0x80
                            let isMulticastV6 = bytes[0] == 0xFF
                            if !isUnspecified, !isLoopbackV6, !isLinkLocalV6, !isMulticastV6 {
                                ipv6Candidates.insert(name)
                            }
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return ipv4Candidates.sorted().first ?? ipv6Candidates.sorted().first
    }

    private func allocatePort(preferring preferredPort: Int?) -> Int? {
        if let preferredPort, preferredPort > 1024, preferredPort < 65535 {
            if isPortBindable(preferredPort) {
                return preferredPort
            }
        }
        return allocateFreePort()
    }

    private func isPortBindable(_ port: Int) -> Bool {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { close(sock) }

        var reuse: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return bindResult == 0
    }

    private func allocateFreePort() -> Int? {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return nil }
        defer { close(sock) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { return nil }

        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(sock, $0, &len)
            }
        }
        guard nameResult == 0 else { return nil }
        return Int(UInt16(bigEndian: addr.sin_port))
    }
}

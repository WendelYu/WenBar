import Foundation
import AppKit
import DiskArbitration
import Darwin
import os
import WenBarCore

struct BusyVolumeAlertState: Identifiable, Sendable {
    let id = UUID()
    let volume: VolumeDescriptor
    let processes: [OccupyingProcess]
    let errorMessage: String
}

struct EjectOperationProgress: Sendable, Equatable {
    enum Phase: Sendable, Equatable {
        case cleaning
        case ejecting
        case checkingBusyProcesses
    }

    let volumeID: String
    let volumeName: String
    let phase: Phase
    let mode: DiskCleanupMode
    let scannedDirectories: Int
    let removedCount: Int
    let currentDirectoryName: String
}

private struct OperationCancelState: Sendable {
    var skipCleanup: Bool = false
    var cancelAll: Bool = false
}

private struct EjectFailure: Error, Sendable {
    let code: Int
    let message: String
}

@MainActor
@Observable
final class ExternalDriveManager {
    var externalVolumes: [VolumeDescriptor] = []
    var busyAlert: BusyVolumeAlertState?
    var statusMessage: String?
    var isProcessing: Bool = false
    var activeProgress: EjectOperationProgress?
    var activityRevision: Int = 0

    // System-level anti-pollution preferences
    var dontWriteUSBStores: Bool = false
    var dontWriteNetworkStores: Bool = false

    private let settingsStore: SettingsStore
    private var observers: [NSObjectProtocol] = []
    private let cancelLock = OSAllocatedUnfairLock(initialState: OperationCancelState())
    private var activityMonitor: VolumeActivityMonitor!
    @ObservationIgnored var onVolumesChanged: (() -> Void)?

    init(settingsStore: SettingsStore) {
        self.settingsStore = settingsStore
        self.activityMonitor = VolumeActivityMonitor { [weak self] in
            Task { @MainActor [weak self] in
                self?.activityRevision &+= 1
            }
        }
        refreshVolumes()
        refreshSystemAntiPollutionFlags()
        startObservingMountEvents()
    }

    func activitySummary(for volume: VolumeDescriptor) -> VolumeActivitySummary {
        _ = activityRevision
        return activityMonitor.summary(for: volume.mountPoint)
    }

    func refreshVolumes(newlyMountedURL: URL? = nil) {
        let keys: [URLResourceKey] = [
            .volumeNameKey,
            .volumeLocalizedFormatDescriptionKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityKey,
            .volumeIsRemovableKey,
            .volumeIsEjectableKey,
            .volumeIsInternalKey,
            .volumeIsReadOnlyKey,
            .volumeIsLocalKey
        ]

        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: keys,
            options: [.skipHiddenVolumes]
        ) else {
            externalVolumes = []
            activityMonitor.syncMonitoredVolumes([])
            return
        }

        var found: [VolumeDescriptor] = []
        for url in urls {
            guard let rv = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            let isInternal = rv.volumeIsInternal ?? true
            let isRemovable = rv.volumeIsRemovable ?? false
            let isEjectable = rv.volumeIsEjectable ?? false
            let isLocal = rv.volumeIsLocal ?? true

            // Keep external / removable / ejectable local drives, skip network shares unless mounted under /Volumes as removable
            let isExternal = !isInternal || isRemovable || isEjectable
            guard isExternal && isLocal && url.path != "/" else { continue }

            let name = rv.volumeName ?? url.lastPathComponent
            let fsType = rv.volumeLocalizedFormatDescription ?? "Unknown"
            let total = Int64(rv.volumeTotalCapacity ?? 0)
            let available = Int64(rv.volumeAvailableCapacity ?? 0)
            let isReadOnly = rv.volumeIsReadOnly ?? false
            let isTimeMachine = DiskSafetyGuard.detectTimeMachineMarkers(at: url)

            found.append(
                VolumeDescriptor(
                    name: name,
                    mountPoint: url,
                    fileSystemType: fsType,
                    totalBytes: total,
                    availableBytes: available,
                    isExternal: isExternal,
                    isRemovable: isRemovable,
                    isEjectable: isEjectable,
                    isReadOnly: isReadOnly,
                    isInternal: isInternal,
                    isTimeMachine: isTimeMachine
                )
            )
        }

        externalVolumes = found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let writableMounts = externalVolumes
            .filter { !$0.isReadOnly && !$0.isTimeMachine }
            .map(\.mountPoint)
        let newlyMounted: Set<String> = newlyMountedURL.map { [$0.standardizedFileURL.path] } ?? []
        activityMonitor.syncMonitoredVolumes(writableMounts, newlyMountedPaths: newlyMounted)
        onVolumesChanged?()
    }

    func hasMetadataNeverIndex(for volume: VolumeDescriptor) -> Bool {
        let marker = volume.mountPoint.appendingPathComponent(".metadata_never_index")
        return FileManager.default.fileExists(atPath: marker.path)
    }

    func toggleMetadataNeverIndex(for volume: VolumeDescriptor) {
        guard case .success = DiskSafetyGuard.validateForCleanup(volume) else {
            statusMessage = "该卷受安全保护（只读或 Time Machine 备份盘），无法写入防索引标记。"
            return
        }
        let marker = volume.mountPoint.appendingPathComponent(".metadata_never_index")
        do {
            if FileManager.default.fileExists(atPath: marker.path) {
                try FileManager.default.removeItem(at: marker)
                statusMessage = "已移除 \(volume.name) 的 Spotlight 防索引标记"
            } else {
                try Data().write(to: marker, options: .atomic)
                statusMessage = "已为 \(volume.name) 写入 .metadata_never_index，阻止 Spotlight 索引"
            }
        } catch {
            statusMessage = "操作失败：\(error.localizedDescription)"
        }
    }

    func refreshSystemAntiPollutionFlags() {
        let defaults = UserDefaults(suiteName: "com.apple.desktopservices")
        dontWriteUSBStores = defaults?.bool(forKey: "DSDontWriteUSBStores") ?? false
        dontWriteNetworkStores = defaults?.bool(forKey: "DSDontWriteNetworkStores") ?? false
    }

    func setDontWriteUSBStores(_ enabled: Bool) {
        let defaults = UserDefaults(suiteName: "com.apple.desktopservices")
        defaults?.set(enabled, forKey: "DSDontWriteUSBStores")
        defaults?.synchronize()
        dontWriteUSBStores = enabled
    }

    func setDontWriteNetworkStores(_ enabled: Bool) {
        let defaults = UserDefaults(suiteName: "com.apple.desktopservices")
        defaults?.set(enabled, forKey: "DSDontWriteNetworkStores")
        defaults?.synchronize()
        dontWriteNetworkStores = enabled
    }

    func restartFinder() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        task.arguments = ["Finder"]
        try? task.run()
    }

    func cleanAndEject(volume: VolumeDescriptor, modeOverride: DiskCleanupMode? = nil) {
        guard !isProcessing else { return }
        Task {
            await performCleanAndEject(volumes: [volume], cleanFirst: true, modeOverride: modeOverride)
        }
    }

    func deepCleanAndEject(volume: VolumeDescriptor) {
        cleanAndEject(volume: volume, modeOverride: .deepFull)
    }

    func ejectOnly(volume: VolumeDescriptor) {
        guard !isProcessing else { return }
        Task {
            await performCleanAndEject(volumes: [volume], cleanFirst: false, modeOverride: nil)
        }
    }

    func cleanAndEjectAll(modeOverride: DiskCleanupMode? = nil) {
        guard !isProcessing else { return }
        let snapshot = externalVolumes
        guard !snapshot.isEmpty else { return }
        Task {
            await performCleanAndEject(volumes: snapshot, cleanFirst: true, modeOverride: modeOverride)
        }
    }

    /// Cancels ongoing junk scanning and proceeds directly to eject the volume.
    func skipCurrentCleanupAndEject() {
        cancelLock.withLock { $0.skipCleanup = true }
        statusMessage = "正在跳过剩余清理并立即推出…"
    }

    /// Cancels the ongoing cleanup/eject workflow without ejecting.
    func cancelCurrentOperation() {
        cancelLock.withLock { $0.cancelAll = true }
        statusMessage = "正在取消操作…"
    }

    func forceEject(volume: VolumeDescriptor) {
        guard !isProcessing else { return }
        Task {
            isProcessing = true
            activeProgress = EjectOperationProgress(
                volumeID: volume.id,
                volumeName: volume.name,
                phase: .ejecting,
                mode: .smartFast,
                scannedDirectories: 0,
                removedCount: 0,
                currentDirectoryName: volume.name
            )
            defer {
                activeProgress = nil
                isProcessing = false
            }

            let monitor = activityMonitor!
            let result = await Task.detached(priority: .userInitiated) {
                _ = monitor.pauseAndSnapshot(for: volume.mountPoint)
                return Self.ejectVolumeSync(at: volume.mountPoint, force: true)
            }.value

            switch result {
            case .success:
                busyAlert = nil
                statusMessage = "已强制推出 \(volume.name)"
                NotificationService.shared.post(title: "已强制推出磁盘", body: "\(volume.name) 已安全断开。")
                refreshVolumes()
            case let .failure(err):
                if !volume.isReadOnly && !volume.isTimeMachine {
                    monitor.startMonitoring(mountPoint: volume.mountPoint, trackedSinceMount: false)
                }
                statusMessage = "强制推出失败：\(err.message)"
            }
        }
    }

    private struct SingleVolumeOutcome: Sendable {
        let volume: VolumeDescriptor
        let cleanedCount: Int
        let freedBytes: Int64
        let skippedCleanup: Bool
        let cancelledAll: Bool
        let skippedTimeMachine: Bool
        let usedSmartFast: Bool
        let ejectFailure: EjectFailure?
        let occupyingProcesses: [OccupyingProcess]
    }

    private func performCleanAndEject(
        volumes: [VolumeDescriptor],
        cleanFirst: Bool,
        modeOverride: DiskCleanupMode?
    ) async {
        isProcessing = true
        cancelLock.withLock {
            $0.skipCleanup = false
            $0.cancelAll = false
        }
        defer {
            activeProgress = nil
            isProcessing = false
        }

        let rules = settingsStore.settings.enabledJunkRules
        let effectiveMode = modeOverride ?? settingsStore.settings.diskCleanupMode
        let skipDevDirs = settingsStore.settings.skipHeavyDevDirectoriesOnCleanup
        let timeBudgetSeconds = settingsStore.settings.cleanupTimeBudgetSeconds
        let timeBudget: TimeInterval? = timeBudgetSeconds > 0 ? TimeInterval(timeBudgetSeconds) : nil
        let monitor = activityMonitor!
        let cancelLock = self.cancelLock

        // Single volume or multi-volume concurrent execution via TaskGroup
        let outcomes: [SingleVolumeOutcome]
        if volumes.count == 1, let single = volumes.first {
            let outcome = await processSingleVolume(
                volume: single,
                cleanFirst: cleanFirst,
                rules: rules,
                mode: effectiveMode,
                skipDevDirs: skipDevDirs,
                timeBudget: timeBudget,
                monitor: monitor,
                cancelLock: cancelLock
            )
            outcomes = [outcome]
        } else {
            outcomes = await withTaskGroup(of: SingleVolumeOutcome.self, returning: [SingleVolumeOutcome].self) { group in
                for volume in volumes {
                    group.addTask {
                        await self.processSingleVolume(
                            volume: volume,
                            cleanFirst: cleanFirst,
                            rules: rules,
                            mode: effectiveMode,
                            skipDevDirs: skipDevDirs,
                            timeBudget: timeBudget,
                            monitor: monitor,
                            cancelLock: cancelLock
                        )
                    }
                }
                var collected: [SingleVolumeOutcome] = []
                for await item in group {
                    collected.append(item)
                }
                return collected
            }
        }

        refreshVolumes()

        if outcomes.allSatisfy({ $0.cancelledAll }) {
            statusMessage = "已取消清理与推出操作"
            return
        }

        if let failed = outcomes.first(where: { $0.ejectFailure != nil }),
           let failure = failed.ejectFailure {
            busyAlert = BusyVolumeAlertState(
                volume: failed.volume,
                processes: failed.occupyingProcesses,
                errorMessage: failure.message
            )
            statusMessage = "推出 \(failed.volume.name) 失败：设备正忙"
            return
        }

        let succeeded = outcomes.filter { !$0.cancelledAll && $0.ejectFailure == nil }
        guard !succeeded.isEmpty else { return }

        let cleanedTotal = succeeded.reduce(0) { $0 + $1.cleanedCount }
        let freedBytesTotal = succeeded.reduce(Int64(0)) { $0 + $1.freedBytes }
        let anySkippedCleanup = succeeded.contains { $0.skippedCleanup }
        let anyTimeMachine = succeeded.contains { $0.skippedTimeMachine }
        let names = succeeded.map(\.volume.name).joined(separator: "、")
        let sizeText = ByteCountFormatter.string(fromByteCount: freedBytesTotal, countStyle: .file)

        if anyTimeMachine && succeeded.count == 1 {
            statusMessage = "已跳过 Time Machine 备份盘 \(names) 的清理，仅执行推出。"
            NotificationService.shared.post(title: "外接磁盘已安全推出", body: "\(names) 可以安全拔出了。")
        } else if cleanFirst && cleanedTotal > 0 {
            let suffix = anySkippedCleanup ? "（已跳过剩余扫描）" : ""
            statusMessage = "已清理 \(cleanedTotal) 个垃圾文件（\(sizeText)）并推出 \(names)\(suffix)"
            NotificationService.shared.post(
                title: "外接磁盘已清理并安全推出",
                body: "\(names)：清理了 \(cleanedTotal) 项系统垃圾（\(sizeText)）。"
            )
        } else {
            let suffix = anySkippedCleanup ? "（已跳过清理）" : ""
            statusMessage = "已安全推出 \(names)\(suffix)"
            NotificationService.shared.post(title: "外接磁盘已安全推出", body: "\(names) 可以安全拔出了。")
        }
    }

    private func processSingleVolume(
        volume: VolumeDescriptor,
        cleanFirst: Bool,
        rules: Set<JunkRule>,
        mode: DiskCleanupMode,
        skipDevDirs: Bool,
        timeBudget: TimeInterval?,
        monitor: VolumeActivityMonitor,
        cancelLock: OSAllocatedUnfairLock<OperationCancelState>
    ) async -> SingleVolumeOutcome {
        let canClean: Bool
        let skippedTM: Bool
        if cleanFirst {
            switch DiskSafetyGuard.validateForCleanup(volume) {
            case .success:
                canClean = true
                skippedTM = false
            case let .failure(reason):
                canClean = false
                skippedTM = (reason == .timeMachineBackup)
            }
        } else {
            canClean = false
            skippedTM = false
        }

        // Flush and stop FSEventStream before cleanup/unmount so our monitor cannot interfere with unmount.
        let activitySnapshot = await Task.detached(priority: .userInitiated) {
            monitor.pauseAndSnapshot(for: volume.mountPoint)
        }.value

        var cleanedCount = 0
        var freedBytes: Int64 = 0
        var skippedCleanup = false
        let usedSmartFast = (mode == .smartFast)

        if canClean {
            activeProgress = EjectOperationProgress(
                volumeID: volume.id,
                volumeName: volume.name,
                phase: .cleaning,
                mode: mode,
                scannedDirectories: 0,
                removedCount: 0,
                currentDirectoryName: volume.name
            )

            let cleanOptions: JunkCleanOptions
            if mode == .smartFast {
                let expandedTargets = JunkFileCleaner.expandTargetDirectoriesWithAncestors(
                    rootDirectory: volume.mountPoint,
                    dirtyDirectories: activitySnapshot.dirtyDirectories
                )
                cleanOptions = JunkCleanOptions(
                    timeBudgetSeconds: timeBudget,
                    skipHeavyDevDirectories: skipDevDirs,
                    targetDirectories: expandedTargets,
                    recursiveSubtrees: activitySnapshot.overflowSubtrees
                )
            } else {
                cleanOptions = JunkCleanOptions(
                    timeBudgetSeconds: timeBudget,
                    skipHeavyDevDirectories: skipDevDirs,
                    targetDirectories: nil
                )
            }

            let volumeID = volume.id
            let volumeName = volume.name
            let report = await Task.detached(priority: .userInitiated) {
                JunkFileCleaner.clean(
                    rootDirectory: volume.mountPoint,
                    rules: rules,
                    options: cleanOptions,
                    isCancelled: {
                        cancelLock.withLock { $0.skipCleanup || $0.cancelAll }
                    },
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self else { return }
                            self.activeProgress = EjectOperationProgress(
                                volumeID: volumeID,
                                volumeName: volumeName,
                                phase: .cleaning,
                                mode: mode,
                                scannedDirectories: progress.scannedDirectories,
                                removedCount: progress.removedCount,
                                currentDirectoryName: progress.currentDirectoryName
                            )
                        }
                    }
                )
            }.value

            cleanedCount = report.removedCount
            freedBytes = report.freedBytes
            skippedCleanup = report.wasCancelled || report.hitTimeBudget

            let cancelAllRequested = cancelLock.withLock { $0.cancelAll }
            if cancelAllRequested {
                if !volume.isReadOnly && !volume.isTimeMachine {
                    monitor.startMonitoring(mountPoint: volume.mountPoint, trackedSinceMount: false)
                }
                return SingleVolumeOutcome(
                    volume: volume,
                    cleanedCount: cleanedCount,
                    freedBytes: freedBytes,
                    skippedCleanup: true,
                    cancelledAll: true,
                    skippedTimeMachine: skippedTM,
                    usedSmartFast: usedSmartFast,
                    ejectFailure: nil,
                    occupyingProcesses: []
                )
            }
        }

        activeProgress = EjectOperationProgress(
            volumeID: volume.id,
            volumeName: volume.name,
            phase: .ejecting,
            mode: mode,
            scannedDirectories: 0,
            removedCount: cleanedCount,
            currentDirectoryName: volume.name
        )

        let ejectResult = await Task.detached(priority: .userInitiated) {
            Self.ejectVolumeSync(at: volume.mountPoint, force: false)
        }.value

        switch ejectResult {
        case .success:
            return SingleVolumeOutcome(
                volume: volume,
                cleanedCount: cleanedCount,
                freedBytes: freedBytes,
                skippedCleanup: skippedCleanup,
                cancelledAll: false,
                skippedTimeMachine: skippedTM,
                usedSmartFast: usedSmartFast,
                ejectFailure: nil,
                occupyingProcesses: []
            )
        case let .failure(failure):
            if !volume.isReadOnly && !volume.isTimeMachine {
                monitor.startMonitoring(mountPoint: volume.mountPoint, trackedSinceMount: false)
            }
            activeProgress = EjectOperationProgress(
                volumeID: volume.id,
                volumeName: volume.name,
                phase: .checkingBusyProcesses,
                mode: mode,
                scannedDirectories: 0,
                removedCount: cleanedCount,
                currentDirectoryName: volume.name
            )
            let processes = await Task.detached(priority: .userInitiated) {
                Self.detectOccupyingProcesses(at: volume.mountPoint)
            }.value
            return SingleVolumeOutcome(
                volume: volume,
                cleanedCount: cleanedCount,
                freedBytes: freedBytes,
                skippedCleanup: skippedCleanup,
                cancelledAll: false,
                skippedTimeMachine: skippedTM,
                usedSmartFast: usedSmartFast,
                ejectFailure: failure,
                occupyingProcesses: processes
            )
        }
    }

    private func startObservingMountEvents() {
        let nc = NSWorkspace.shared.notificationCenter

        let mountObs = nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] note in
            let mountedURL = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
            Task { @MainActor in
                self?.refreshVolumes(newlyMountedURL: mountedURL)
            }
        }
        observers.append(mountObs)

        for name in [NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            let obs = nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.refreshVolumes()
                }
            }
            observers.append(obs)
        }
    }

    /// Fast O(open file descriptors) occupancy detection using `lsof -n -P -F pcLu -- <mountPoint>` (NO `+D` directory walk!).
    private nonisolated static func detectOccupyingProcesses(at mountPoint: URL) -> [OccupyingProcess] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-n", "-P", "-F", "pcLu", "--", mountPoint.path]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        let semaphore = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            semaphore.signal()
        }

        do {
            try process.run()
            if semaphore.wait(timeout: .now() + 2.5) == .timedOut, process.isRunning {
                process.terminate()
                _ = semaphore.wait(timeout: .now() + 0.3)
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let output = String(data: data, encoding: .utf8) ?? ""
            return LsofParser.parseMachineOutput(output)
        } catch {
            return []
        }
    }

    private nonisolated static func ejectVolumeSync(at mountPoint: URL, force: Bool) -> Result<Void, EjectFailure> {
        var workspaceErrorMessage: String?

        // First try NSWorkspace unmountAndEjectDevice when not forcing so Finder cleanly closes windows for this volume.
        if !force {
            do {
                try NSWorkspace.shared.unmountAndEjectDevice(at: mountPoint)
                return .success(())
            } catch {
                workspaceErrorMessage = error.localizedDescription
            }
        }

        guard let session = DASessionCreate(kCFAllocatorDefault) else {
            return .failure(EjectFailure(
                code: -1,
                message: workspaceErrorMessage ?? "无法创建 DiskArbitration 会话"
            ))
        }

        let queue = DispatchQueue(label: "com.wenbar.diskarbitration")
        DASessionSetDispatchQueue(session, queue)
        defer { DASessionSetDispatchQueue(session, nil) }

        guard let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, mountPoint as CFURL) else {
            return .failure(EjectFailure(
                code: -2,
                message: workspaceErrorMessage ?? "找不到磁盘设备句柄"
            ))
        }

        final class CallbackBox: @unchecked Sendable {
            let semaphore = DispatchSemaphore(value: 0)
            var status: DAReturn = DAReturn(kDAReturnSuccess)
            var message: String = "推出失败"
        }

        let box = CallbackBox()
        let options: DADiskUnmountOptions = DADiskUnmountOptions(
            force ? kDADiskUnmountOptionForce : kDADiskUnmountOptionDefault
        )

        let unmountCallback: DADiskUnmountCallback = { _, dissenter, context in
            guard let context else { return }
            let state = Unmanaged<CallbackBox>.fromOpaque(context).takeUnretainedValue()
            if let dissenter {
                state.status = DADissenterGetStatus(dissenter)
                if let str = DADissenterGetStatusString(dissenter) as String?, !str.isEmpty {
                    state.message = str
                } else {
                    state.message = "卷正在被其他程序占用"
                }
            }
            state.semaphore.signal()
        }

        let ctx = Unmanaged.passUnretained(box).toOpaque()
        DADiskUnmount(disk, options, unmountCallback, ctx)
        // Use a shorter timeout when falling back after NSWorkspace failure so busy disks don't stall twice.
        let unmountTimeout: TimeInterval = force ? 12 : 4
        let waitResult = box.semaphore.wait(timeout: .now() + unmountTimeout)

        if waitResult == .timedOut {
            return .failure(EjectFailure(
                code: Int(kDAReturnBusy),
                message: workspaceErrorMessage ?? "等待卷卸载超时（系统可能正在同步缓存或被占用）"
            ))
        }

        if box.status != DAReturn(kDAReturnSuccess) {
            return .failure(EjectFailure(
                code: Int(box.status),
                message: box.message
            ))
        }

        // Eject whole physical media if ejectable (best effort after volume is cleanly unmounted).
        let wholeDisk = DADiskCopyWholeDisk(disk) ?? disk
        let ejectBox = CallbackBox()
        let ejectCallback: DADiskEjectCallback = { _, dissenter, context in
            guard let context else { return }
            let state = Unmanaged<CallbackBox>.fromOpaque(context).takeUnretainedValue()
            if let dissenter {
                state.status = DADissenterGetStatus(dissenter)
            }
            state.semaphore.signal()
        }
        DADiskEject(
            wholeDisk,
            DADiskEjectOptions(kDADiskEjectOptionDefault),
            ejectCallback,
            Unmanaged.passUnretained(ejectBox).toOpaque()
        )
        _ = ejectBox.semaphore.wait(timeout: .now() + 5)

        return .success(())
    }
}

import Foundation
import CoreServices
import os

struct VolumeActivitySnapshot: Sendable, Equatable {
    let mountPath: String
    let trackedSinceMount: Bool
    let dirtyDirectories: Set<String>
    let overflowSubtrees: Set<String>
    let eventCount: Int
}

struct VolumeActivitySummary: Sendable, Equatable {
    let isTracking: Bool
    let trackedSinceMount: Bool
    let dirtyDirectoryCount: Int
}

/// Lightweight directory-level FSEvents watcher for mounted external volumes.
/// Records only directories modified during the current mount session so eject cleanup runs in O(dirtyDirs) instead of O(allFiles).
final class VolumeActivityMonitor: @unchecked Sendable {
    private static let maxTrackedDirtyDirectories = 10_000
    private static let maxTrackedOverflowSubtrees = 256

    private struct DirtyState {
        var trackedSinceMount: Bool
        var dirtyDirectories: Set<String> = []
        var overflowSubtrees: Set<String> = []
        var eventCount: Int = 0
        var lastNotifyTime: CFAbsoluteTime = 0
    }

    private final class WatchedVolume: @unchecked Sendable {
        let mountPath: String
        let canonicalMountPath: String?
        let stateLock: OSAllocatedUnfairLock<DirtyState>
        var stream: FSEventStreamRef?
        let onDirtyChanged: (@Sendable () -> Void)?

        init(
            mountPath: String,
            trackedSinceMount: Bool,
            onDirtyChanged: (@Sendable () -> Void)?
        ) {
            self.mountPath = Self.normalizePath(mountPath)
            self.canonicalMountPath = Self.realPath(self.mountPath)
            self.stateLock = OSAllocatedUnfairLock(
                initialState: DirtyState(trackedSinceMount: trackedSinceMount)
            )
            self.onDirtyChanged = onDirtyChanged
        }

        func recordEvents(paths: [String], flags: [FSEventStreamEventFlags]) {
            let shouldNotify: Bool = stateLock.withLock { state in
                for index in 0..<min(paths.count, flags.count) {
                    let flag = flags[index]
                    let ignoredMask = UInt32(
                        kFSEventStreamEventFlagMount
                        | kFSEventStreamEventFlagUnmount
                        | kFSEventStreamEventFlagHistoryDone
                        | kFSEventStreamEventFlagEventIdsWrapped
                    )
                    if (flag & ignoredMask) != 0 {
                        continue
                    }

                    let normalized = Self.normalizePath(paths[index])
                    guard isInsideVolume(normalized) else { continue }
                    state.eventCount += 1

                    let overflowMask = UInt32(
                        kFSEventStreamEventFlagMustScanSubDirs
                        | kFSEventStreamEventFlagUserDropped
                        | kFSEventStreamEventFlagKernelDropped
                    )

                    if (flag & overflowMask) != 0 {
                        if normalized != mountPath && normalized != canonicalMountPath {
                            if state.overflowSubtrees.count < VolumeActivityMonitor.maxTrackedOverflowSubtrees {
                                state.overflowSubtrees.insert(normalized)
                            }
                        }
                    } else if normalized != mountPath && normalized != canonicalMountPath {
                        if state.dirtyDirectories.count < VolumeActivityMonitor.maxTrackedDirtyDirectories {
                            state.dirtyDirectories.insert(normalized)
                        }
                    }
                }

                let now = CFAbsoluteTimeGetCurrent()
                if (now - state.lastNotifyTime) >= 1.2 {
                    state.lastNotifyTime = now
                    return true
                }
                return false
            }

            if shouldNotify {
                onDirtyChanged?()
            }
        }

        func snapshot() -> VolumeActivitySnapshot {
            stateLock.withLock { state in
                VolumeActivitySnapshot(
                    mountPath: mountPath,
                    trackedSinceMount: state.trackedSinceMount,
                    dirtyDirectories: state.dirtyDirectories,
                    overflowSubtrees: state.overflowSubtrees,
                    eventCount: state.eventCount
                )
            }
        }

        func summary() -> VolumeActivitySummary {
            stateLock.withLock { state in
                VolumeActivitySummary(
                    isTracking: true,
                    trackedSinceMount: state.trackedSinceMount,
                    dirtyDirectoryCount: state.dirtyDirectories.count + state.overflowSubtrees.count
                )
            }
        }

        private func isInsideVolume(_ path: String) -> Bool {
            if path == mountPath || path.hasPrefix(mountPath + "/") {
                return true
            }
            if let canonicalMountPath, path == canonicalMountPath || path.hasPrefix(canonicalMountPath + "/") {
                return true
            }
            return false
        }

        static func normalizePath(_ path: String) -> String {
            let standardized = (path as NSString).standardizingPath
            if standardized.count > 1 && standardized.hasSuffix("/") {
                return String(standardized.dropLast())
            }
            return standardized
        }

        private static func realPath(_ path: String) -> String? {
            guard let resolved = realpath(path, nil) else { return nil }
            defer { free(resolved) }
            return normalizePath(String(cString: resolved))
        }
    }

    private let eventsQueue = DispatchQueue(label: "com.wenbar.disk.fsevents", qos: .utility)
    private let streamsLock = OSAllocatedUnfairLock<[String: WatchedVolume]>(initialState: [:])
    private let onDirtyChanged: (@Sendable () -> Void)?

    init(onDirtyChanged: (@Sendable () -> Void)? = nil) {
        self.onDirtyChanged = onDirtyChanged
    }

    deinit {
        stopAll()
    }

    /// Synchronizes active FSEventStreams with the current list of external volume mount points.
    func syncMonitoredVolumes(
        _ mountPoints: [URL],
        newlyMountedPaths: Set<String> = []
    ) {
        let normalizedDesired = Set(mountPoints.map { WatchedVolume.normalizePath($0.standardizedFileURL.path) })
        let normalizedNewlyMounted = Set(newlyMountedPaths.map { WatchedVolume.normalizePath($0) })

        let (removed, toStart): ([WatchedVolume], [(path: String, trackedSinceMount: Bool)]) = streamsLock.withLock { map in
            var removedList: [WatchedVolume] = []
            var startList: [(path: String, trackedSinceMount: Bool)] = []
            for (path, watched) in map where !normalizedDesired.contains(path) {
                removedList.append(watched)
                map.removeValue(forKey: path)
            }
            for path in normalizedDesired where map[path] == nil {
                startList.append((path, normalizedNewlyMounted.contains(path)))
            }
            return (removedList, startList)
        }

        for watched in removed {
            teardownStream(watched, flush: false)
        }
        for item in toStart {
            startMonitoring(path: item.path, trackedSinceMount: item.trackedSinceMount)
        }
    }

    func startMonitoring(mountPoint: URL, trackedSinceMount: Bool) {
        let path = WatchedVolume.normalizePath(mountPoint.standardizedFileURL.path)
        startMonitoring(path: path, trackedSinceMount: trackedSinceMount)
    }

    /// Flushes pending FSEvents, stops and releases the stream for `mountPoint` (so it cannot interfere with unmount),
    /// and returns the accumulated dirty directory snapshot.
    func pauseAndSnapshot(for mountPoint: URL) -> VolumeActivitySnapshot {
        let path = WatchedVolume.normalizePath(mountPoint.standardizedFileURL.path)
        let watched = streamsLock.withLock { $0.removeValue(forKey: path) }
        guard let watched else {
            return VolumeActivitySnapshot(
                mountPath: path,
                trackedSinceMount: false,
                dirtyDirectories: [],
                overflowSubtrees: [],
                eventCount: 0
            )
        }
        teardownStream(watched, flush: true)
        return watched.snapshot()
    }

    func stopMonitoring(mountPoint: URL) {
        let path = WatchedVolume.normalizePath(mountPoint.standardizedFileURL.path)
        if let watched = streamsLock.withLock({ $0.removeValue(forKey: path) }) {
            teardownStream(watched, flush: false)
        }
    }

    func stopAll() {
        let all = streamsLock.withLock { map -> [WatchedVolume] in
            let values = Array(map.values)
            map.removeAll()
            return values
        }
        for watched in all {
            teardownStream(watched, flush: false)
        }
    }

    func summary(for mountPoint: URL) -> VolumeActivitySummary {
        let path = WatchedVolume.normalizePath(mountPoint.standardizedFileURL.path)
        let watched = streamsLock.withLock { $0[path] }
        return watched?.summary() ?? VolumeActivitySummary(
            isTracking: false,
            trackedSinceMount: false,
            dirtyDirectoryCount: 0
        )
    }

    // MARK: - Private

    private func startMonitoring(path: String, trackedSinceMount: Bool) {
        let alreadyExists = streamsLock.withLock { $0[path] != nil }
        guard !alreadyExists else { return }

        let watched = WatchedVolume(
            mountPath: path,
            trackedSinceMount: trackedSinceMount,
            onDirtyChanged: onDirtyChanged
        )

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(watched).toOpaque(),
            retain: { ptr in
                guard let ptr else { return nil }
                _ = Unmanaged<WatchedVolume>.fromOpaque(ptr).retain()
                return ptr
            },
            release: { ptr in
                guard let ptr else { return }
                Unmanaged<WatchedVolume>.fromOpaque(ptr).release()
            },
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, clientCallBackInfo, numEvents, eventPaths, eventFlags, _ in
            guard let clientCallBackInfo, numEvents > 0 else { return }
            let watcher = Unmanaged<WatchedVolume>.fromOpaque(clientCallBackInfo).takeUnretainedValue()
            let cfArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
            guard let paths = cfArray as? [String] else { return }
            let flagsArray = Array(UnsafeBufferPointer(start: eventFlags, count: numEvents))
            watcher.recordEvents(paths: paths, flags: flagsArray)
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
            | kFSEventStreamCreateFlagNoDefer
            | kFSEventStreamCreateFlagIgnoreSelf
        )

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            [path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.4,
            flags
        ) else {
            return
        }

        watched.stream = stream
        FSEventStreamSetDispatchQueue(stream, eventsQueue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            watched.stream = nil
            return
        }

        let inserted = streamsLock.withLock { map -> Bool in
            if map[path] != nil {
                return false
            }
            map[path] = watched
            return true
        }

        if !inserted {
            teardownStream(watched, flush: false)
        }
    }

    private func teardownStream(_ watched: WatchedVolume, flush: Bool) {
        guard let stream = watched.stream else { return }
        watched.stream = nil
        if flush {
            FSEventStreamFlushSync(stream)
        }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

import Foundation
import Darwin

public enum DiskCleanupMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case smartFast
    case deepFull

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .smartFast: return "智能快速清理（推荐）"
        case .deepFull: return "深度全盘清理"
        }
    }

    public var subtitle: String {
        switch self {
        case .smartFast:
            return "仅清理卷根目录系统垃圾及本次挂载后变动过的目录，超大/超深 U 盘毫秒级完成"
        case .deepFull:
            return "递归扫描整个磁盘以清理全部历史垃圾文件（支持随时跳过并直接推出）"
        }
    }
}

public enum JunkRule: String, CaseIterable, Codable, Sendable, Identifiable {
    case dsStore
    case appleDouble
    case spotlight
    case trashes
    case fseventsd
    case temporaryItems

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .dsStore: return ".DS_Store"
        case .appleDouble: return "._* (AppleDouble)"
        case .spotlight: return ".Spotlight-V100"
        case .trashes: return ".Trashes"
        case .fseventsd: return ".fseventsd"
        case .temporaryItems: return ".TemporaryItems"
        }
    }

    /// True for macOS volume-root-only system directories that never need recursive directory traversal.
    public var isRootOnly: Bool {
        switch self {
        case .spotlight, .trashes, .fseventsd, .temporaryItems:
            return true
        case .dsStore, .appleDouble:
            return false
        }
    }

    public var requiresRecursion: Bool {
        !isRootOnly
    }

    // Invariant: all JunkRule patterns start with "." (ASCII 0x2E), enabling O(1) first-byte pre-filtering.
    public func matches(fileName: String) -> Bool {
        switch self {
        case .dsStore:
            return fileName == ".DS_Store"
        case .appleDouble:
            return fileName.hasPrefix("._") && fileName.count > 2
        case .spotlight:
            return fileName == ".Spotlight-V100"
        case .trashes:
            return fileName == ".Trashes"
        case .fseventsd:
            return fileName == ".fseventsd"
        case .temporaryItems:
            return fileName == ".TemporaryItems"
        }
    }
}

public struct VolumeDescriptor: Sendable, Equatable, Identifiable {
    public var id: String { mountPoint.path }
    public let name: String
    public let mountPoint: URL
    public let fileSystemType: String
    public let totalBytes: Int64
    public let availableBytes: Int64
    public let isExternal: Bool
    public let isRemovable: Bool
    public let isEjectable: Bool
    public let isReadOnly: Bool
    public let isInternal: Bool
    public let isTimeMachine: Bool

    public init(
        name: String,
        mountPoint: URL,
        fileSystemType: String,
        totalBytes: Int64,
        availableBytes: Int64,
        isExternal: Bool,
        isRemovable: Bool,
        isEjectable: Bool,
        isReadOnly: Bool,
        isInternal: Bool,
        isTimeMachine: Bool
    ) {
        self.name = name
        self.mountPoint = mountPoint
        self.fileSystemType = fileSystemType
        self.totalBytes = totalBytes
        self.availableBytes = availableBytes
        self.isExternal = isExternal
        self.isRemovable = isRemovable
        self.isEjectable = isEjectable
        self.isReadOnly = isReadOnly
        self.isInternal = isInternal
        self.isTimeMachine = isTimeMachine
    }

    public var usedBytes: Int64 {
        max(0, totalBytes - availableBytes)
    }

    public var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return Double(usedBytes) / Double(totalBytes)
    }
}

public enum SafetyRejectionReason: Error, Sendable, Equatable {
    case systemVolume
    case readOnlyVolume
    case internalNonRemovable
    case timeMachineBackup
    case invalidPath
}

public enum DiskSafetyGuard {
    private static let protectedPrefixes = ["/System", "/Library", "/bin", "/sbin", "/usr", "/private", "/dev"]

    public static func validateForCleanup(_ volume: VolumeDescriptor) -> Result<Void, SafetyRejectionReason> {
        let path = volume.mountPoint.standardizedFileURL.path
        if path == "/" || path.isEmpty {
            return .failure(.systemVolume)
        }
        for prefix in protectedPrefixes where path == prefix || path.hasPrefix(prefix + "/") {
            return .failure(.systemVolume)
        }
        if volume.isReadOnly {
            return .failure(.readOnlyVolume)
        }
        if volume.isTimeMachine {
            return .failure(.timeMachineBackup)
        }
        if volume.isInternal && !volume.isExternal && !volume.isRemovable && !volume.isEjectable {
            return .failure(.internalNonRemovable)
        }
        return .success(())
    }

    public static func detectTimeMachineMarkers(at mountPoint: URL, fileManager: FileManager = .default) -> Bool {
        let markers = [
            "Backups.backupdb",
            ".com.apple.timemachine.donotpresent",
            ".TimeMachine.plist",
            "tmbootpicker.efi"
        ]
        for marker in markers {
            let candidate = mountPoint.appendingPathComponent(marker)
            if fileManager.fileExists(atPath: candidate.path) {
                return true
            }
        }
        return false
    }

    public static func validateDirectoryTarget(_ directory: URL) -> Result<Void, SafetyRejectionReason> {
        let path = directory.standardizedFileURL.path
        if path == "/" || path.isEmpty {
            return .failure(.systemVolume)
        }
        for prefix in protectedPrefixes where path == prefix || path.hasPrefix(prefix + "/") {
            return .failure(.systemVolume)
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            return .failure(.invalidPath)
        }
        return .success(())
    }
}

public struct CleanupFailure: Sendable, Equatable {
    public let path: String
    public let message: String

    public init(path: String, message: String) {
        self.path = path
        self.message = message
    }
}

public struct CleanupProgress: Sendable, Equatable {
    public let scannedDirectories: Int
    public let scannedEntries: Int
    public let removedCount: Int
    public let freedBytes: Int64
    public let currentDirectoryName: String

    public init(
        scannedDirectories: Int,
        scannedEntries: Int,
        removedCount: Int,
        freedBytes: Int64,
        currentDirectoryName: String
    ) {
        self.scannedDirectories = scannedDirectories
        self.scannedEntries = scannedEntries
        self.removedCount = removedCount
        self.freedBytes = freedBytes
        self.currentDirectoryName = currentDirectoryName
    }
}

public struct JunkCleanOptions: Sendable, Equatable {
    public static let defaultSkippedDirectories: Set<String> = [
        ".git", ".hg", ".svn",
        "node_modules", "Pods", "DerivedData",
        ".venv", "venv", "__pycache__", ".gradle", ".cargo"
    ]

    /// Maximum directory depth to descend (nil = unlimited). Depth 0 is the root directory itself.
    public var maxDepth: Int?
    /// Optional wall-clock time budget in seconds (nil or <= 0 = unlimited).
    public var timeBudgetSeconds: TimeInterval?
    /// Skip common massive developer/build directories during deep recursive scans.
    public var skipHeavyDevDirectories: Bool
    /// Directory names skipped when `skipHeavyDevDirectories` is enabled.
    public var skippedDirectoryNames: Set<String>
    /// When non-nil, only the root directory (depth 0) plus these exact subdirectories (non-recursively) are scanned.
    public var targetDirectories: Set<String>?
    /// Subdirectories that require recursive scanning even in targeted mode (e.g. FSEvents MustScanSubDirs).
    public var recursiveSubtrees: Set<String>

    public static let `default` = JunkCleanOptions()

    public init(
        maxDepth: Int? = nil,
        timeBudgetSeconds: TimeInterval? = nil,
        skipHeavyDevDirectories: Bool = false,
        skippedDirectoryNames: Set<String> = JunkCleanOptions.defaultSkippedDirectories,
        targetDirectories: Set<String>? = nil,
        recursiveSubtrees: Set<String> = []
    ) {
        self.maxDepth = maxDepth
        self.timeBudgetSeconds = timeBudgetSeconds
        self.skipHeavyDevDirectories = skipHeavyDevDirectories
        self.skippedDirectoryNames = skippedDirectoryNames
        self.targetDirectories = targetDirectories
        self.recursiveSubtrees = recursiveSubtrees
    }
}

public struct CleanupReport: Sendable, Equatable {
    public let removedCount: Int
    public let freedBytes: Int64
    public let failures: [CleanupFailure]
    public let scannedDirectories: Int
    public let scannedEntries: Int
    public let wasCancelled: Bool
    public let hitTimeBudget: Bool
    public let durationSeconds: Double

    public init(
        removedCount: Int,
        freedBytes: Int64,
        failures: [CleanupFailure],
        scannedDirectories: Int = 0,
        scannedEntries: Int = 0,
        wasCancelled: Bool = false,
        hitTimeBudget: Bool = false,
        durationSeconds: Double = 0
    ) {
        self.removedCount = removedCount
        self.freedBytes = freedBytes
        self.failures = failures
        self.scannedDirectories = scannedDirectories
        self.scannedEntries = scannedEntries
        self.wasCancelled = wasCancelled
        self.hitTimeBudget = hitTimeBudget
        self.durationSeconds = durationSeconds
    }
}

/// High-performance POSIX junk cleaner that never follows symlinks.
/// Uses `open(..., O_NOFOLLOW)` + `fdopendir` + `readdir` (`d_type` + first-byte `.` pre-filter) + `fstatat`/`unlinkat`
/// to avoid per-file `lstat`/URL allocations, performs single-pass directory tree removal, and supports targeted FSEvents mode.
public enum JunkFileCleaner {
    private static let dotByte = CChar(0x2E) // '.'

    public static func clean(
        rootDirectory: URL,
        rules: Set<JunkRule>,
        options: JunkCleanOptions = .default,
        fileManager: FileManager = .default,
        isCancelled: (@Sendable () -> Bool)? = nil,
        onProgress: (@Sendable (CleanupProgress) -> Void)? = nil
    ) -> CleanupReport {
        let startTime = CFAbsoluteTimeGetCurrent()
        guard !rules.isEmpty else {
            return CleanupReport(removedCount: 0, freedBytes: 0, failures: [])
        }

        let resolvedRoot = rootDirectory.standardizedFileURL
        let rootPath = normalizeDirectoryPath(resolvedRoot.path)
        var rootStat = stat()
        guard lstat(rootPath, &rootStat) == 0,
              (rootStat.st_mode & S_IFMT) == S_IFDIR else {
            return CleanupReport(
                removedCount: 0,
                freedBytes: 0,
                failures: [CleanupFailure(path: rootPath, message: "Invalid or symlinked root directory")]
            )
        }

        let recursiveRules = rules.filter { $0.requiresRecursion }
        let hasRecursiveRules = !recursiveRules.isEmpty
        let deadline: CFAbsoluteTime? = {
            if let budget = options.timeBudgetSeconds, budget > 0 {
                return startTime + budget
            }
            return nil
        }()

        var state = ScanState(
            deadline: deadline,
            isCancelled: isCancelled,
            onProgress: onProgress
        )

        if let targetDirs = options.targetDirectories {
            // Targeted (FSEvents / smart fast) mode:
            // 1. Always scan volume root at depth 0 with ALL rules (root-only + recursive).
            if let rootHandle = openDirectoryNoFollow(rootPath) {
                defer { closedir(rootHandle) }
                var ignoredStack: [(String, Int)] = []
                scanOpenDirectory(
                    dirHandle: rootHandle,
                    dirPath: rootPath,
                    depth: 0,
                    activeRules: rules,
                    descendIntoChildren: false,
                    options: options,
                    fileManager: fileManager,
                    stack: &ignoredStack,
                    state: &state
                )
            }

            // 2. If recursive rules exist, clean targeted dirty directories and any overflow subtrees.
            if hasRecursiveRules && !state.shouldStop() {
                let canonicalRoot = realPathString(rootPath)
                var visitedNormalizedPaths: Set<String> = [rootPath]
                if let canonicalRoot {
                    visitedNormalizedPaths.insert(canonicalRoot)
                }

                // First process any subtrees that require recursive traversal (e.g. FSEvents MustScanSubDirs).
                for rawSubtree in options.recursiveSubtrees.sorted() {
                    if state.shouldStop() { break }
                    guard let opened = openRelativeDirectoryNoFollow(
                        rootPath: rootPath,
                        canonicalRoot: canonicalRoot,
                        targetPath: rawSubtree
                    ) else {
                        continue
                    }

                    let subtreePath = opened.resolvedPath
                    if !visitedNormalizedPaths.insert(subtreePath).inserted {
                        closedir(opened.handle)
                        continue
                    }

                    var stack: [(String, Int)] = []
                    scanOpenDirectory(
                        dirHandle: opened.handle,
                        dirPath: subtreePath,
                        depth: opened.relativeDepth,
                        activeRules: recursiveRules,
                        descendIntoChildren: true,
                        options: options,
                        fileManager: fileManager,
                        stack: &stack,
                        state: &state
                    )
                    closedir(opened.handle)

                    drainRecursiveStack(
                        stack: &stack,
                        visitedPaths: &visitedNormalizedPaths,
                        recursiveRules: recursiveRules,
                        options: options,
                        fileManager: fileManager,
                        state: &state
                    )
                }

                // Then process individual dirty directories (non-recursively, O(1) per dirty dir).
                for rawDir in targetDirs.sorted() {
                    if state.shouldStop() { break }
                    guard let opened = openRelativeDirectoryNoFollow(
                        rootPath: rootPath,
                        canonicalRoot: canonicalRoot,
                        targetPath: rawDir
                    ) else {
                        continue
                    }

                    if !visitedNormalizedPaths.insert(opened.resolvedPath).inserted {
                        closedir(opened.handle)
                        continue
                    }

                    var ignoredStack: [(String, Int)] = []
                    scanOpenDirectory(
                        dirHandle: opened.handle,
                        dirPath: opened.resolvedPath,
                        depth: opened.relativeDepth,
                        activeRules: recursiveRules,
                        descendIntoChildren: false,
                        options: options,
                        fileManager: fileManager,
                        stack: &ignoredStack,
                        state: &state
                    )
                    closedir(opened.handle)
                }
            }
        } else {
            // Full recursive mode (short-circuits to depth 0 when only root-only rules are enabled).
            var stack: [(String, Int)] = []
            if let rootHandle = openDirectoryNoFollow(rootPath) {
                defer { closedir(rootHandle) }
                scanOpenDirectory(
                    dirHandle: rootHandle,
                    dirPath: rootPath,
                    depth: 0,
                    activeRules: rules,
                    descendIntoChildren: hasRecursiveRules,
                    options: options,
                    fileManager: fileManager,
                    stack: &stack,
                    state: &state
                )
            }

            if hasRecursiveRules && !stack.isEmpty && !state.shouldStop() {
                var visited: Set<String> = [rootPath]
                drainRecursiveStack(
                    stack: &stack,
                    visitedPaths: &visited,
                    recursiveRules: recursiveRules,
                    options: options,
                    fileManager: fileManager,
                    state: &state
                )
            }
        }

        state.emitFinalProgress(rootName: resolvedRoot.lastPathComponent)
        let elapsed = max(0, CFAbsoluteTimeGetCurrent() - startTime)
        return CleanupReport(
            removedCount: state.removedCount,
            freedBytes: state.freedBytes,
            failures: state.failures,
            scannedDirectories: state.scannedDirectories,
            scannedEntries: state.scannedEntries,
            wasCancelled: state.wasCancelled,
            hitTimeBudget: state.hitTimeBudget,
            durationSeconds: elapsed
        )
    }

    /// Expands a set of dirty directory paths inside `rootDirectory` to include their intermediate ancestor directories
    /// up to (but not including) `rootDirectory`. Paths outside `rootDirectory` are ignored.
    public static func expandTargetDirectoriesWithAncestors(
        rootDirectory: URL,
        dirtyDirectories: Set<String>
    ) -> Set<String> {
        let rootPath = normalizeDirectoryPath(rootDirectory.standardizedFileURL.path)
        let canonicalRoot = realPathString(rootPath)
        var expanded: Set<String> = []

        for raw in dirtyDirectories {
            let normalized = normalizeDirectoryPath(raw)
            guard let relative = relativeComponents(
                rootPath: rootPath,
                canonicalRoot: canonicalRoot,
                targetPath: normalized
            ), !relative.isEmpty else {
                continue
            }

            var current = rootPath
            for comp in relative {
                current = joinPath(current, comp)
                expanded.insert(current)
            }
        }
        return expanded
    }

    // MARK: - Internal Scan State & POSIX Helpers

    private struct ScanState {
        let deadline: CFAbsoluteTime?
        let isCancelled: (@Sendable () -> Bool)?
        let onProgress: (@Sendable (CleanupProgress) -> Void)?

        var removedCount: Int = 0
        var freedBytes: Int64 = 0
        var scannedDirectories: Int = 0
        var scannedEntries: Int = 0
        var failures: [CleanupFailure] = []
        var wasCancelled: Bool = false
        var hitTimeBudget: Bool = false
        var lastProgressEmitTime: CFAbsoluteTime = 0

        mutating func shouldStop() -> Bool {
            if wasCancelled || hitTimeBudget {
                return true
            }
            if let isCancelled, isCancelled() {
                wasCancelled = true
                return true
            }
            if let deadline, CFAbsoluteTimeGetCurrent() >= deadline {
                hitTimeBudget = true
                return true
            }
            return false
        }

        mutating func maybeEmitProgress(currentDirectoryPath: String) {
            guard let onProgress else { return }
            let now = CFAbsoluteTimeGetCurrent()
            if scannedDirectories == 1 || (now - lastProgressEmitTime) >= 0.12 {
                lastProgressEmitTime = now
                let name = (currentDirectoryPath as NSString).lastPathComponent
                onProgress(
                    CleanupProgress(
                        scannedDirectories: scannedDirectories,
                        scannedEntries: scannedEntries,
                        removedCount: removedCount,
                        freedBytes: freedBytes,
                        currentDirectoryName: name
                    )
                )
            }
        }

        mutating func emitFinalProgress(rootName: String) {
            guard let onProgress else { return }
            onProgress(
                CleanupProgress(
                    scannedDirectories: scannedDirectories,
                    scannedEntries: scannedEntries,
                    removedCount: removedCount,
                    freedBytes: freedBytes,
                    currentDirectoryName: rootName
                )
            )
        }
    }

    private static func drainRecursiveStack(
        stack: inout [(String, Int)],
        visitedPaths: inout Set<String>,
        recursiveRules: Set<JunkRule>,
        options: JunkCleanOptions,
        fileManager: FileManager,
        state: inout ScanState
    ) {
        while let (currentPath, depth) = stack.popLast() {
            if state.shouldStop() { break }
            if !visitedPaths.insert(currentPath).inserted { continue }
            guard let dirHandle = openDirectoryNoFollow(currentPath) else { continue }
            defer { closedir(dirHandle) }

            scanOpenDirectory(
                dirHandle: dirHandle,
                dirPath: currentPath,
                depth: depth,
                activeRules: recursiveRules,
                descendIntoChildren: true,
                options: options,
                fileManager: fileManager,
                stack: &stack,
                state: &state
            )
        }
    }

    private static func scanOpenDirectory(
        dirHandle: UnsafeMutablePointer<DIR>,
        dirPath: String,
        depth: Int,
        activeRules: Set<JunkRule>,
        descendIntoChildren: Bool,
        options: JunkCleanOptions,
        fileManager: FileManager,
        stack: inout [(String, Int)],
        state: inout ScanState
    ) {
        state.scannedDirectories += 1
        state.maybeEmitProgress(currentDirectoryPath: dirPath)

        let dfd = dirfd(dirHandle)
        let canDescend: Bool = {
            guard descendIntoChildren else { return false }
            if let maxDepth = options.maxDepth, depth >= maxDepth {
                return false
            }
            return true
        }()

        var entryCheckCounter = 0

        while let entry = readdir(dirHandle) {
            state.scannedEntries += 1
            entryCheckCounter += 1
            if entryCheckCounter >= 256 {
                entryCheckCounter = 0
                if state.shouldStop() { return }
            }

            let dType = Int32(entry.pointee.d_type)

            withUnsafePointer(to: &entry.pointee.d_name) { tuplePtr in
                tuplePtr.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { cName in
                    let first = cName[0]
                    if first == 0 { return }
                    let startsWithDot = (first == dotByte)

                    if startsWithDot {
                        let second = cName[1]
                        if second == 0 { return } // "."
                        if second == dotByte && cName[2] == 0 { return } // ".."
                    } else {
                        // Fast path: non-dot entries can never match any JunkRule.
                        // Skip non-directories immediately with 0 lstat() and 0 String/URL allocations!
                        if dType != DT_DIR && dType != DT_UNKNOWN {
                            return
                        }
                        if !canDescend {
                            return
                        }
                        if dType == DT_UNKNOWN {
                            var st = stat()
                            guard fstatat(dfd, cName, &st, AT_SYMLINK_NOFOLLOW) == 0,
                                  (st.st_mode & S_IFMT) == S_IFDIR else {
                                return
                            }
                        }
                        let name = String(cString: cName)
                        if options.skipHeavyDevDirectories && options.skippedDirectoryNames.contains(name) {
                            return
                        }
                        stack.append((joinPath(dirPath, name), depth + 1))
                        return
                    }

                    // Dot-prefixed entry: check junk rules first.
                    let name = String(cString: cName)
                    if activeRules.contains(where: { $0.matches(fileName: name) }) {
                        let childPath = joinPath(dirPath, name)
                        var isDir = false
                        var isSymlink = false
                        var statLoaded = false
                        var childStat = stat()

                        if dType == DT_DIR {
                            isDir = true
                        } else if dType == DT_LNK {
                            isSymlink = true
                        } else if dType == DT_REG {
                            isDir = false
                        } else {
                            if fstatat(dfd, cName, &childStat, AT_SYMLINK_NOFOLLOW) == 0 {
                                statLoaded = true
                                let ft = childStat.st_mode & S_IFMT
                                isDir = (ft == S_IFDIR)
                                isSymlink = (ft == S_IFLNK)
                            }
                        }

                        if isDir && !isSymlink {
                            let result = removeDirectoryTreePosix(
                                fullPath: childPath,
                                fileManager: fileManager,
                                state: &state
                            )
                            switch result {
                            case let .success(freed):
                                state.removedCount += 1
                                state.freedBytes += freed
                            case let .failure(message):
                                if !state.wasCancelled && !state.hitTimeBudget {
                                    state.failures.append(CleanupFailure(path: childPath, message: message))
                                }
                            }
                        } else {
                            if !statLoaded {
                                _ = fstatat(dfd, cName, &childStat, AT_SYMLINK_NOFOLLOW)
                            }
                            let size = Int64(max(0, childStat.st_size))
                            if unlinkat(dfd, cName, 0) == 0 {
                                state.removedCount += 1
                                state.freedBytes += size
                            } else {
                                let errCode = errno
                                do {
                                    try fileManager.removeItem(atPath: childPath)
                                    state.removedCount += 1
                                    state.freedBytes += size
                                } catch {
                                    let msg = String(cString: strerror(errCode))
                                    state.failures.append(CleanupFailure(path: childPath, message: msg))
                                }
                            }
                        }
                        return
                    }

                    // Non-junk dot-prefixed entry: descend only if it is a real directory (never follow symlinks).
                    guard canDescend else { return }
                    if dType == DT_LNK { return }
                    var isDir = (dType == DT_DIR)
                    if dType == DT_UNKNOWN {
                        var st = stat()
                        if fstatat(dfd, cName, &st, AT_SYMLINK_NOFOLLOW) == 0 {
                            isDir = (st.st_mode & S_IFMT) == S_IFDIR
                        }
                    }
                    if isDir {
                        if options.skipHeavyDevDirectories && options.skippedDirectoryNames.contains(name) {
                            return
                        }
                        stack.append((joinPath(dirPath, name), depth + 1))
                    }
                }
            }
        }
    }

    private enum TreeRemovalResult {
        case success(Int64)
        case failure(String)
    }

    /// Single-pass iterative post-order directory removal that computes freed bytes while deleting.
    /// Uses at most 1 open directory FD at a time (immune to EMFILE on arbitrarily deep trees) and never follows symlinks.
    private static func removeDirectoryTreePosix(
        fullPath: String,
        fileManager: FileManager,
        state: inout ScanState
    ) -> TreeRemovalResult {
        var totalBytes: Int64 = 0
        var workStack: [(path: String, visited: Bool)] = [(fullPath, false)]
        var firstError: String?
        var checkCounter = 0

        while let (currentPath, visited) = workStack.popLast() {
            if state.shouldStop() {
                return .failure("Cancelled")
            }

            if visited {
                if rmdir(currentPath) != 0 {
                    let err = errno
                    if err != ENOENT {
                        do {
                            try fileManager.removeItem(atPath: currentPath)
                        } catch {
                            if firstError == nil {
                                firstError = String(cString: strerror(err))
                            }
                        }
                    }
                }
                continue
            }

            guard let handle = openDirectoryNoFollow(currentPath) else {
                let err = errno
                if err != ENOENT && firstError == nil {
                    firstError = String(cString: strerror(err))
                }
                continue
            }

            workStack.append((currentPath, true))
            let dfd = dirfd(handle)

            while let entry = readdir(handle) {
                checkCounter += 1
                if checkCounter >= 256 {
                    checkCounter = 0
                    if state.shouldStop() {
                        closedir(handle)
                        return .failure("Cancelled")
                    }
                }

                let dType = Int32(entry.pointee.d_type)
                withUnsafePointer(to: &entry.pointee.d_name) { tuplePtr in
                    tuplePtr.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { cName in
                        if cName[0] == 0 { return }
                        if cName[0] == dotByte {
                            if cName[1] == 0 { return }
                            if cName[1] == dotByte && cName[2] == 0 { return }
                        }

                        var isDir = (dType == DT_DIR)
                        var st = stat()
                        var statLoaded = false

                        if dType == DT_UNKNOWN {
                            if fstatat(dfd, cName, &st, AT_SYMLINK_NOFOLLOW) == 0 {
                                statLoaded = true
                                isDir = (st.st_mode & S_IFMT) == S_IFDIR
                            }
                        }

                        if isDir {
                            let childName = String(cString: cName)
                            workStack.append((joinPath(currentPath, childName), false))
                        } else {
                            if !statLoaded {
                                if fstatat(dfd, cName, &st, AT_SYMLINK_NOFOLLOW) == 0 {
                                    totalBytes += Int64(max(0, st.st_size))
                                }
                            } else {
                                totalBytes += Int64(max(0, st.st_size))
                            }
                            if unlinkat(dfd, cName, 0) != 0 {
                                let err = errno
                                if err != ENOENT {
                                    let childName = String(cString: cName)
                                    let childPath = joinPath(currentPath, childName)
                                    do {
                                        try fileManager.removeItem(atPath: childPath)
                                    } catch {
                                        if firstError == nil {
                                            firstError = String(cString: strerror(err))
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            closedir(handle)
        }

        var checkStat = stat()
        if lstat(fullPath, &checkStat) == 0 {
            return .failure(firstError ?? "Failed to remove directory")
        }
        return .success(totalBytes)
    }

    private static func openDirectoryNoFollow(_ path: String) -> UnsafeMutablePointer<DIR>? {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        guard let dir = fdopendir(fd) else {
            close(fd)
            return nil
        }
        return dir
    }

    private struct OpenedRelativeDirectory {
        let handle: UnsafeMutablePointer<DIR>
        let resolvedPath: String
        let relativeDepth: Int
    }

    /// Walks from `rootPath` to `targetPath` component-by-component with `openat(..., O_NOFOLLOW)`.
    /// Rejects any path outside `rootPath` or traversing any symlink inside `rootPath`.
    private static func openRelativeDirectoryNoFollow(
        rootPath: String,
        canonicalRoot: String?,
        targetPath: String
    ) -> OpenedRelativeDirectory? {
        let normalizedTarget = normalizeDirectoryPath(targetPath)
        guard let components = relativeComponents(
            rootPath: rootPath,
            canonicalRoot: canonicalRoot,
            targetPath: normalizedTarget
        ), !components.isEmpty else {
            return nil
        }

        var currentFD = open(rootPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard currentFD >= 0 else { return nil }

        var resolved = rootPath
        for comp in components {
            let nextFD = openat(currentFD, comp, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            close(currentFD)
            guard nextFD >= 0 else { return nil }
            currentFD = nextFD
            resolved = joinPath(resolved, comp)
        }

        guard let handle = fdopendir(currentFD) else {
            close(currentFD)
            return nil
        }
        return OpenedRelativeDirectory(
            handle: handle,
            resolvedPath: resolved,
            relativeDepth: components.count
        )
    }

    private static func relativeComponents(
        rootPath: String,
        canonicalRoot: String?,
        targetPath: String
    ) -> [String]? {
        let suffix: Substring
        if targetPath == rootPath || (canonicalRoot != nil && targetPath == canonicalRoot) {
            return []
        } else if rootPath == "/" {
            guard targetPath.hasPrefix("/") else { return nil }
            suffix = targetPath.dropFirst(1)
        } else if targetPath.hasPrefix(rootPath + "/") {
            suffix = targetPath.dropFirst(rootPath.count + 1)
        } else if let canonicalRoot, targetPath.hasPrefix(canonicalRoot + "/") {
            suffix = targetPath.dropFirst(canonicalRoot.count + 1)
        } else {
            return nil
        }

        var parts: [String] = []
        for rawPart in suffix.split(separator: "/") {
            if rawPart.isEmpty || rawPart == "." || rawPart == ".." {
                return nil
            }
            parts.append(String(rawPart))
        }
        return parts
    }

    private static func normalizeDirectoryPath(_ path: String) -> String {
        let standardized = (path as NSString).standardizingPath
        if standardized.count > 1 && standardized.hasSuffix("/") {
            return String(standardized.dropLast())
        }
        return standardized
    }

    private static func realPathString(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return normalizeDirectoryPath(String(cString: resolved))
    }

    @inline(__always)
    private static func joinPath(_ parent: String, _ child: String) -> String {
        if parent == "/" {
            return "/" + child
        }
        return parent + "/" + child
    }
}

public struct OccupyingProcess: Sendable, Equatable, Identifiable {
    public var id: Int { pid }
    public let pid: Int
    public let command: String
    public let user: String

    public init(pid: Int, command: String, user: String) {
        self.pid = pid
        self.command = command
        self.user = user
    }
}

/// Parses `lsof` standard tabular output or `-F pcLu` machine output into deduplicated processes.
public enum LsofParser {
    public static func parseStandardOutput(_ output: String) -> [OccupyingProcess] {
        var seenPids = Set<Int>()
        var results: [OccupyingProcess] = []

        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 3 else { continue }
            // Skip header row: COMMAND PID USER ...
            if parts[0] == "COMMAND" && parts[1] == "PID" { continue }
            guard let pid = Int(parts[1]), !seenPids.contains(pid) else { continue }
            seenPids.insert(pid)
            results.append(OccupyingProcess(pid: pid, command: String(parts[0]), user: String(parts[2])))
        }

        return results.sorted { $0.pid < $1.pid }
    }

    /// Parses `lsof -n -P -F pcLu -- <mountPoint>` machine output safely, preserving spaces in command names.
    public static func parseMachineOutput(_ output: String) -> [OccupyingProcess] {
        var seenPids = Set<Int>()
        var results: [OccupyingProcess] = []

        var currentPid: Int?
        var currentCommand: String?
        var currentLogin: String?
        var currentUid: String?

        func flushCurrent() {
            guard let pid = currentPid, !seenPids.contains(pid) else { return }
            seenPids.insert(pid)
            let cmd = (currentCommand?.isEmpty == false) ? currentCommand! : "PID \(pid)"
            let user = (currentLogin?.isEmpty == false) ? currentLogin! : (currentUid ?? "-")
            results.append(OccupyingProcess(pid: pid, command: cmd, user: user))
        }

        for rawLine in output.split(whereSeparator: \.isNewline) {
            guard let field = rawLine.first else { continue }
            let value = String(rawLine.dropFirst())
            switch field {
            case "p":
                flushCurrent()
                currentPid = Int(value)
                currentCommand = nil
                currentLogin = nil
                currentUid = nil
            case "c":
                currentCommand = value
            case "L":
                currentLogin = value
            case "u":
                currentUid = value
            default:
                break
            }
        }
        flushCurrent()

        return results.sorted { $0.pid < $1.pid }
    }
}

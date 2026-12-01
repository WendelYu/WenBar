import XCTest
@testable import WenBarCore

final class DiskCleanerTests: XCTestCase {
    func testSafetyGuardBlocksProtectedAndTimeMachineVolumes() {
        let rootVol = VolumeDescriptor(
            name: "Macintosh HD",
            mountPoint: URL(fileURLWithPath: "/"),
            fileSystemType: "APFS",
            totalBytes: 500_000,
            availableBytes: 100_000,
            isExternal: false,
            isRemovable: false,
            isEjectable: false,
            isReadOnly: false,
            isInternal: true,
            isTimeMachine: false
        )
        if case .failure(.systemVolume) = DiskSafetyGuard.validateForCleanup(rootVol) {} else {
            XCTFail("Expected .systemVolume rejection")
        }

        let tmVol = VolumeDescriptor(
            name: "Time Machine",
            mountPoint: URL(fileURLWithPath: "/Volumes/TM"),
            fileSystemType: "APFS",
            totalBytes: 2_000_000,
            availableBytes: 500_000,
            isExternal: true,
            isRemovable: true,
            isEjectable: true,
            isReadOnly: false,
            isInternal: false,
            isTimeMachine: true
        )
        if case .failure(.timeMachineBackup) = DiskSafetyGuard.validateForCleanup(tmVol) {} else {
            XCTFail("Expected .timeMachineBackup rejection")
        }

        let roVol = VolumeDescriptor(
            name: "Installer",
            mountPoint: URL(fileURLWithPath: "/Volumes/Installer"),
            fileSystemType: "HFS+",
            totalBytes: 1_000_000,
            availableBytes: 0,
            isExternal: true,
            isRemovable: true,
            isEjectable: true,
            isReadOnly: true,
            isInternal: false,
            isTimeMachine: false
        )
        if case .failure(.readOnlyVolume) = DiskSafetyGuard.validateForCleanup(roVol) {} else {
            XCTFail("Expected .readOnlyVolume rejection")
        }

        let usbVol = VolumeDescriptor(
            name: "MY_USB",
            mountPoint: URL(fileURLWithPath: "/Volumes/MY_USB"),
            fileSystemType: "ExFAT",
            totalBytes: 64_000_000,
            availableBytes: 32_000_000,
            isExternal: true,
            isRemovable: true,
            isEjectable: true,
            isReadOnly: false,
            isInternal: false,
            isTimeMachine: false
        )
        if case .success = DiskSafetyGuard.validateForCleanup(usbVol) {} else {
            XCTFail("Expected USB volume to be allowed")
        }
    }

    func testJunkFileCleanerDeletesJunkWithoutFollowingSymlinks() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("WenBarCleanerTest-\(UUID().uuidString)", isDirectory: true)
        let targetDir = base.appendingPathComponent("Drive", isDirectory: true)
        let subDir = targetDir.appendingPathComponent("Docs", isDirectory: true)
        let outsideDir = base.appendingPathComponent("Outside", isDirectory: true)

        try fm.createDirectory(at: subDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        // Junk files inside targetDir
        let ds1 = targetDir.appendingPathComponent(".DS_Store")
        let ds2 = subDir.appendingPathComponent(".DS_Store")
        let ad1 = subDir.appendingPathComponent("._notes.txt")
        let spotlight = targetDir.appendingPathComponent(".Spotlight-V100", isDirectory: true)
        try fm.createDirectory(at: spotlight, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: spotlight.appendingPathComponent("store.db"))
        try Data("ds".utf8).write(to: ds1)
        try Data("ds2".utf8).write(to: ds2)
        try Data("ad".utf8).write(to: ad1)

        // Normal file that must survive
        let keepFile = subDir.appendingPathComponent("report.pdf")
        try Data("important".utf8).write(to: keepFile)

        // Outside file linked via symlink inside targetDir — MUST NOT BE DELETED
        let outsideDS = outsideDir.appendingPathComponent(".DS_Store")
        try Data("outside".utf8).write(to: outsideDS)
        let linkURL = targetDir.appendingPathComponent("LinkToOutside")
        try fm.createSymbolicLink(at: linkURL, withDestinationURL: outsideDir)

        let report = JunkFileCleaner.clean(
            rootDirectory: targetDir,
            rules: [.dsStore, .appleDouble, .spotlight]
        )

        XCTAssertEqual(report.removedCount, 4)
        XCTAssertTrue(report.failures.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: ds1.path))
        XCTAssertFalse(fm.fileExists(atPath: ds2.path))
        XCTAssertFalse(fm.fileExists(atPath: ad1.path))
        XCTAssertFalse(fm.fileExists(atPath: spotlight.path))
        XCTAssertTrue(fm.fileExists(atPath: keepFile.path))
        XCTAssertTrue(fm.fileExists(atPath: outsideDS.path), "Symlink target must never be traversed or cleaned")
    }

    func testLsofParser() {
        let sample = """
        COMMAND   PID USER   FD   TYPE DEVICE SIZE/OFF NODE NAME
        Finder    512 ven    12r   DIR    1,9      512    2 /Volumes/USB
        zsh      1400 ven   cwd    DIR    1,9      512    2 /Volumes/USB/work
        zsh      1400 ven   10r   REG    1,9     1024    9 /Volumes/USB/a.txt
        """
        let procs = LsofParser.parseStandardOutput(sample)
        XCTAssertEqual(procs.count, 2)
        XCTAssertEqual(procs[0], OccupyingProcess(pid: 512, command: "Finder", user: "ven"))
        XCTAssertEqual(procs[1], OccupyingProcess(pid: 1400, command: "zsh", user: "ven"))
    }

    func testLsofMachineOutputParserHandlesSpacesAndUidFallback() {
        let machineSample = """
        p512
        cFinder
        u501
        Lven
        fcwd
        p1400
        cGoogle Chrome Helper
        u501
        Lven
        f12
        p88
        cmds_stores
        u0
        f4
        p1400
        cGoogle Chrome Helper
        u501
        Lven
        """
        let procs = LsofParser.parseMachineOutput(machineSample)
        XCTAssertEqual(procs.count, 3)
        XCTAssertEqual(procs[0], OccupyingProcess(pid: 88, command: "mds_stores", user: "0"))
        XCTAssertEqual(procs[1], OccupyingProcess(pid: 512, command: "Finder", user: "ven"))
        XCTAssertEqual(procs[2], OccupyingProcess(pid: 1400, command: "Google Chrome Helper", user: "ven"))
    }

    func testRootOnlyRulesShortCircuitWithoutDescending() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("WenBarRootOnlyTest-\(UUID().uuidString)", isDirectory: true)
        let deep = base.appendingPathComponent("a/b/c/d/e/f", isDirectory: true)
        let spotlight = base.appendingPathComponent(".Spotlight-V100/Store-V2", isDirectory: true)
        try fm.createDirectory(at: deep, withIntermediateDirectories: true)
        try fm.createDirectory(at: spotlight, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        try Data("indexdata".utf8).write(to: spotlight.appendingPathComponent("index.db"))
        let deepDS = deep.appendingPathComponent(".DS_Store")
        try Data("ds".utf8).write(to: deepDS)

        let report = JunkFileCleaner.clean(
            rootDirectory: base,
            rules: [.spotlight, .trashes, .fseventsd, .temporaryItems]
        )

        XCTAssertEqual(report.removedCount, 1)
        XCTAssertEqual(report.freedBytes, Int64("indexdata".utf8.count))
        XCTAssertEqual(report.scannedDirectories, 1, "Root-only rules must not traverse subdirectories")
        XCTAssertFalse(fm.fileExists(atPath: base.appendingPathComponent(".Spotlight-V100").path))
        XCTAssertTrue(fm.fileExists(atPath: deepDS.path))
    }

    func testTargetedSmartFastModeCleansRootAndDirtyDirsOnlyWithoutSymlinkEscape() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("WenBarSmartFastTest-\(UUID().uuidString)", isDirectory: true)
        let drive = base.appendingPathComponent("USB", isDirectory: true)
        let dirtyA = drive.appendingPathComponent("DirtyA", isDirectory: true)
        let dirtySubB = dirtyA.appendingPathComponent("SubB", isDirectory: true)
        let untouchedDeep = drive.appendingPathComponent("Untouched/L2/L3", isDirectory: true)
        let outside = base.appendingPathComponent("Outside", isDirectory: true)

        try fm.createDirectory(at: dirtySubB, withIntermediateDirectories: true)
        try fm.createDirectory(at: untouchedDeep, withIntermediateDirectories: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let rootSpotlight = drive.appendingPathComponent(".Spotlight-V100", isDirectory: true)
        try fm.createDirectory(at: rootSpotlight, withIntermediateDirectories: true)
        try Data("sp".utf8).write(to: rootSpotlight.appendingPathComponent("db"))

        let ancestorDS = dirtyA.appendingPathComponent(".DS_Store")
        let dirtyAD = dirtySubB.appendingPathComponent("._photo.jpg")
        let untouchedDS = untouchedDeep.appendingPathComponent(".DS_Store")
        let outsideDS = outside.appendingPathComponent(".DS_Store")

        try Data("a".utf8).write(to: ancestorDS)
        try Data("bb".utf8).write(to: dirtyAD)
        try Data("ccc".utf8).write(to: untouchedDS)
        try Data("out".utf8).write(to: outsideDS)

        let linkOut = drive.appendingPathComponent("LinkOut")
        try fm.createSymbolicLink(at: linkOut, withDestinationURL: outside)

        let expanded = JunkFileCleaner.expandTargetDirectoriesWithAncestors(
            rootDirectory: drive,
            dirtyDirectories: [dirtySubB.path, linkOut.path, outside.path]
        )

        let report = JunkFileCleaner.clean(
            rootDirectory: drive,
            rules: Set(JunkRule.allCases),
            options: JunkCleanOptions(targetDirectories: expanded)
        )

        XCTAssertEqual(report.removedCount, 3)
        XCTAssertEqual(report.scannedDirectories, 3, "Should only scan root + DirtyA + SubB")
        XCTAssertFalse(fm.fileExists(atPath: rootSpotlight.path))
        XCTAssertFalse(fm.fileExists(atPath: ancestorDS.path))
        XCTAssertFalse(fm.fileExists(atPath: dirtyAD.path))
        XCTAssertTrue(fm.fileExists(atPath: untouchedDS.path), "Untouched deep directory must not be traversed in smart fast mode")
        XCTAssertTrue(fm.fileExists(atPath: outsideDS.path), "Symlink escape target must never be touched")
    }

    func testSkipHeavyDevDirectoriesPrunesGitAndNodeModules() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("WenBarSkipDevTest-\(UUID().uuidString)", isDirectory: true)
        let gitObj = base.appendingPathComponent(".git/objects", isDirectory: true)
        let nodePkg = base.appendingPathComponent("node_modules/pkg", isDirectory: true)
        let srcDir = base.appendingPathComponent("src", isDirectory: true)

        try fm.createDirectory(at: gitObj, withIntermediateDirectories: true)
        try fm.createDirectory(at: nodePkg, withIntermediateDirectories: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let gitDS = gitObj.appendingPathComponent(".DS_Store")
        let nodeDS = nodePkg.appendingPathComponent(".DS_Store")
        let srcDS = srcDir.appendingPathComponent(".DS_Store")
        try Data("1".utf8).write(to: gitDS)
        try Data("2".utf8).write(to: nodeDS)
        try Data("3".utf8).write(to: srcDS)

        let report = JunkFileCleaner.clean(
            rootDirectory: base,
            rules: [.dsStore],
            options: JunkCleanOptions(skipHeavyDevDirectories: true)
        )

        XCTAssertEqual(report.removedCount, 1)
        XCTAssertFalse(fm.fileExists(atPath: srcDS.path))
        XCTAssertTrue(fm.fileExists(atPath: gitDS.path))
        XCTAssertTrue(fm.fileExists(atPath: nodeDS.path))
    }

    func testCancellationStopsCleanupImmediately() throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("WenBarCancelTest-\(UUID().uuidString)", isDirectory: true)
        let sub = base.appendingPathComponent("sub", isDirectory: true)
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: base) }

        let subDS = sub.appendingPathComponent(".DS_Store")
        try Data("x".utf8).write(to: subDS)

        let report = JunkFileCleaner.clean(
            rootDirectory: base,
            rules: [.dsStore],
            isCancelled: { true }
        )

        XCTAssertTrue(report.wasCancelled)
        XCTAssertTrue(fm.fileExists(atPath: subDS.path))
    }

    func testDiskCleanupSettingsBackwardsCompatibility() throws {
        let decoded = try JSONDecoder().decode(WenBarSettingsModel.self, from: Data("{}".utf8))
        XCTAssertEqual(decoded.diskCleanupMode, .smartFast)
        XCTAssertTrue(decoded.skipHeavyDevDirectoriesOnCleanup)
        XCTAssertEqual(decoded.cleanupTimeBudgetSeconds, 0)
    }
}

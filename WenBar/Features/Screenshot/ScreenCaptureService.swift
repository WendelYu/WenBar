import Cocoa
@preconcurrency import ScreenCaptureKit
import WenBarCore

struct CapturedDisplaySnapshot: @unchecked Sendable {
    let displayID: CGDirectDisplayID
    /// AppKit global screen frame (origin at bottom-left of primary display).
    let appKitFrame: CGRect
    /// CoreGraphics global display frame (origin at top-left of primary display).
    let cgFrame: CGRect
    let scaleFactor: CGFloat
    let image: CGImage
    /// Front-to-back visible windows in display-local top-left coordinates.
    let windows: [DetectedWindowInfo]
}

enum ScreenCaptureError: LocalizedError {
    case permissionDenied
    case stalePermissionAfterUpdate
    case noDisplayFound
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未获得「屏幕录制」权限，请在系统设置中允许 WenBar 后重试。"
        case .stalePermissionAfterUpdate:
            return "检测到录屏权限已因版本更新/重新签名而失效。请点击「重置并重新授权」清除旧授权记录后重新勾选 WenBar。"
        case .noDisplayFound:
            return "未检测到可截取的显示器。"
        case .captureFailed(let detail):
            return "截屏失败：\(detail)"
        }
    }
}

enum ScreenCaptureService {
    private struct ScreenDescriptor: Sendable {
        let displayID: CGDirectDisplayID
        let appKitFrame: CGRect
        let scaleFactor: CGFloat
    }

    static func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    @discardableResult
    static func requestScreenRecordingPermission() -> Bool {
        CGRequestScreenCaptureAccess()
    }

    @MainActor
    static func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Resets stale macOS TCC ScreenCapture records for WenBar (e.g. after ad-hoc rebuild/update),
    /// then prompts and opens System Settings so the user can cleanly re-grant permission.
    @MainActor
    static func resetScreenCaptureTCCAndReauthorize() {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.wenbar.app"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        proc.arguments = ["reset", "ScreenCapture", bundleID]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        try? proc.run()
        proc.waitUntilExit()

        _ = CGRequestScreenCaptureAccess()
        openScreenRecordingSettings()
    }

    static func classifyCaptureError(_ error: Error) -> ScreenCaptureError {
        let nsError = error as NSError
        let msg = error.localizedDescription.lowercased()
        let looksLikeTCCDenied = (nsError.domain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain" && nsError.code == -3801)
            || msg.contains("declined")
            || msg.contains("permission")
            || msg.contains("not permitted")
            || msg.contains("tcc")

        if !CGPreflightScreenCaptureAccess() {
            return .permissionDenied
        }
        if looksLikeTCCDenied {
            // Preflight says granted, yet ScreenCaptureKit refused -> classic stale CDHash TCC drift!
            return .stalePermissionAfterUpdate
        }
        return .captureFailed(error.localizedDescription)
    }

    @MainActor
    static func captureAllDisplays(
        colorSpace: ScreenshotColorSpaceOption = .sRGB,
        excludingWindowIDs: Set<CGWindowID> = []
    ) async throws -> [CapturedDisplaySnapshot] {
        let descriptors = collectScreenDescriptors()
        guard !descriptors.isEmpty else {
            throw ScreenCaptureError.noDisplayFound
        }
        return try await captureDisplays(
            descriptors: descriptors,
            targetDisplayID: nil,
            colorSpace: colorSpace,
            excludingWindowIDs: excludingWindowIDs
        )
    }

    @MainActor
    static func captureDisplayUnderCursor(
        colorSpace: ScreenshotColorSpaceOption = .sRGB,
        excludingWindowIDs: Set<CGWindowID> = []
    ) async throws -> CapturedDisplaySnapshot {
        let descriptors = collectScreenDescriptors()
        guard !descriptors.isEmpty else {
            throw ScreenCaptureError.noDisplayFound
        }
        let mouseLocation = NSEvent.mouseLocation
        let targetID = descriptors.first(where: { $0.appKitFrame.contains(mouseLocation) })?.displayID ?? descriptors[0].displayID
        let snapshots = try await captureDisplays(
            descriptors: descriptors,
            targetDisplayID: targetID,
            colorSpace: colorSpace,
            excludingWindowIDs: excludingWindowIDs
        )
        guard let first = snapshots.first else {
            throw ScreenCaptureError.noDisplayFound
        }
        return first
    }

    /// Lightweight region-only capture using `SCStreamConfiguration.sourceRect` (used by scrolling capture).
    static func captureRegion(
        displayID: CGDirectDisplayID,
        localRect: CGRect,
        scaleFactor: CGFloat,
        colorSpace: ScreenshotColorSpaceOption = .sRGB,
        excludingWindowIDs: Set<CGWindowID> = []
    ) async throws -> CGImage {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw classifyCaptureError(error)
        }

        guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
            throw ScreenCaptureError.noDisplayFound
        }

        let excludedSCWindows = content.windows.filter { excludingWindowIDs.contains($0.windowID) }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedSCWindows)
        let config = SCStreamConfiguration()
        config.sourceRect = localRect
        config.width = max(1, Int(round(localRect.width * scaleFactor)))
        config.height = max(1, Int(round(localRect.height * scaleFactor)))
        config.scalesToFit = false
        config.showsCursor = false
        config.captureResolution = .best
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = (colorSpace == .displayP3) ? CGColorSpace.displayP3 : CGColorSpace.sRGB

        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw classifyCaptureError(error)
        }
    }

    @MainActor
    private static func collectScreenDescriptors() -> [ScreenDescriptor] {
        NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
                return nil
            }
            return ScreenDescriptor(
                displayID: id,
                appKitFrame: screen.frame,
                scaleFactor: max(1.0, screen.backingScaleFactor)
            )
        }
    }

    private struct CaptureJob: @unchecked Sendable {
        let descriptor: ScreenDescriptor
        let scDisplay: SCDisplay
        let filter: SCContentFilter
        let config: SCStreamConfiguration
    }

    private static func captureDisplays(
        descriptors: [ScreenDescriptor],
        targetDisplayID: CGDirectDisplayID?,
        colorSpace: ScreenshotColorSpaceOption,
        excludingWindowIDs: Set<CGWindowID>
    ) async throws -> [CapturedDisplaySnapshot] {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw classifyCaptureError(error)
        }

        let orderedCGWindows = collectOrderedOnScreenWindows(excludingWindowIDs: excludingWindowIDs)
        let excludedSCWindows = content.windows.filter { excludingWindowIDs.contains($0.windowID) }
        let targetColorSpaceName = (colorSpace == .displayP3) ? CGColorSpace.displayP3 : CGColorSpace.sRGB

        let targetDescriptors = targetDisplayID == nil
            ? descriptors
            : descriptors.filter { $0.displayID == targetDisplayID }

        let jobs: [CaptureJob] = targetDescriptors.compactMap { descriptor in
            guard let scDisplay = content.displays.first(where: { $0.displayID == descriptor.displayID }) else {
                return nil
            }
            let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedSCWindows)
            let config = SCStreamConfiguration()
            config.width = max(1, Int(round(descriptor.appKitFrame.width * descriptor.scaleFactor)))
            config.height = max(1, Int(round(descriptor.appKitFrame.height * descriptor.scaleFactor)))
            config.scalesToFit = false
            config.showsCursor = false
            config.captureResolution = .best
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.colorSpaceName = targetColorSpaceName
            return CaptureJob(descriptor: descriptor, scDisplay: scDisplay, filter: filter, config: config)
        }

        guard !jobs.isEmpty else {
            throw ScreenCaptureError.noDisplayFound
        }

        // Capture all displays concurrently to minimize freeze latency on multi-monitor setups.
        let results: [CapturedDisplaySnapshot] = try await withThrowingTaskGroup(of: CapturedDisplaySnapshot.self) { group in
            for job in jobs {
                group.addTask {
                    let cgImage: CGImage
                    do {
                        cgImage = try await SCScreenshotManager.captureImage(
                            contentFilter: job.filter,
                            configuration: job.config
                        )
                    } catch {
                        throw classifyCaptureError(error)
                    }

                    let cgFrame = job.scDisplay.frame
                    let displayLocalBounds = ScreenshotRect(
                        x: 0,
                        y: 0,
                        width: Double(cgFrame.width),
                        height: Double(cgFrame.height)
                    )

                    let localWindows: [DetectedWindowInfo] = orderedCGWindows.compactMap { win in
                        let localRect = ScreenshotRect(
                            x: win.bounds.x - Double(cgFrame.origin.x),
                            y: win.bounds.y - Double(cgFrame.origin.y),
                            width: win.bounds.width,
                            height: win.bounds.height
                        )
                        let clipped = localRect.intersection(displayLocalBounds)
                        guard clipped.width >= 24, clipped.height >= 24 else { return nil }
                        return DetectedWindowInfo(
                            id: win.id,
                            ownerName: win.ownerName,
                            title: win.title,
                            bounds: clipped,
                            layer: win.layer
                        )
                    }

                    return CapturedDisplaySnapshot(
                        displayID: job.descriptor.displayID,
                        appKitFrame: job.descriptor.appKitFrame,
                        cgFrame: cgFrame,
                        scaleFactor: job.descriptor.scaleFactor,
                        image: cgImage,
                        windows: localWindows
                    )
                }
            }

            var collected: [CapturedDisplaySnapshot] = []
            collected.reserveCapacity(jobs.count)
            for try await snapshot in group {
                collected.append(snapshot)
            }
            return collected
        }

        if results.isEmpty {
            throw ScreenCaptureError.noDisplayFound
        }
        return results
    }

    /// Reads front-to-back window bounds in global CoreGraphics (top-left origin) space.
    private static func collectOrderedOnScreenWindows(excludingWindowIDs: Set<CGWindowID>) -> [DetectedWindowInfo] {
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        var windows: [DetectedWindowInfo] = []
        windows.reserveCapacity(infoList.count)

        for dict in infoList {
            guard let windowNumber = dict[kCGWindowNumber as String] as? UInt32 else { continue }
            if excludingWindowIDs.contains(windowNumber) { continue }

            let layer = (dict[kCGWindowLayer as String] as? Int) ?? 0
            // Keep normal app windows (0) and standard floating panels/popovers (up to 25),
            // skipping system desktop backdrop (<0) and high system overlays/menu bar extras (>25).
            if layer < 0 || layer > 25 { continue }

            let alpha = (dict[kCGWindowAlpha as String] as? Double) ?? 1.0
            if alpha <= 0.05 { continue }

            if let ownerPID = dict[kCGWindowOwnerPID as String] as? pid_t, ownerPID == ownPID {
                // Skip WenBar's own status bar / menu windows during auto-window-snap.
                continue
            }

            let ownerName = (dict[kCGWindowOwnerName as String] as? String) ?? ""
            if ownerName == "Window Server" || ownerName == "Control Center" || ownerName == "Notification Center" {
                if layer >= 20 { continue }
            }

            guard let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary,
                  let cgRect = CGRect(dictionaryRepresentation: boundsDict),
                  cgRect.width >= 24,
                  cgRect.height >= 24 else {
                continue
            }

            let title = (dict[kCGWindowName as String] as? String) ?? ""
            windows.append(DetectedWindowInfo(
                id: windowNumber,
                ownerName: ownerName,
                title: title,
                bounds: ScreenshotRect(
                    x: Double(cgRect.origin.x),
                    y: Double(cgRect.origin.y),
                    width: Double(cgRect.width),
                    height: Double(cgRect.height)
                ),
                layer: layer
            ))
        }
        return windows
    }
}

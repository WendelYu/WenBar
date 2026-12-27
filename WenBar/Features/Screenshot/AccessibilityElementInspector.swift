import Cocoa
@preconcurrency import ApplicationServices
import WenBarCore

/// Optional, strictly opt-in Accessibility sub-element detector (like iShot's smart UI element snap).
/// Never prompts unless the user explicitly enables sub-element snapping in Settings.
@MainActor
enum AccessibilityElementInspector {
    static func isTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    static func requestPermissionAndOpenSettings() -> Bool {
        let promptKey = "AXTrustedCheckOptionPrompt" as CFString
        let options = [promptKey: kCFBooleanTrue as Any] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        if !trusted,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        return trusted
    }

    /// Queries the UI element directly under `cgGlobalPoint` (CoreGraphics top-left coordinates)
    /// and maps its frame into display-local top-left coordinates.
    static func elementAt(
        cgGlobalPoint: CGPoint,
        displayCGFrame: CGRect
    ) -> DetectedWindowInfo? {
        guard AXIsProcessTrusted() else { return nil }

        let systemWide = AXUIElementCreateSystemWide()
        var elementRef: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(
            systemWide,
            Float(cgGlobalPoint.x),
            Float(cgGlobalPoint.y),
            &elementRef
        )
        guard err == .success, let element = elementRef else { return nil }

        // Ignore WenBar's own UI
        var pid: pid_t = 0
        if AXUIElementGetPid(element, &pid) == .success,
           pid == ProcessInfo.processInfo.processIdentifier {
            return nil
        }

        guard let globalFrame = frameOf(element: element) else { return nil }
        let localRect = ScreenshotRect(
            x: Double(globalFrame.origin.x - displayCGFrame.origin.x),
            y: Double(globalFrame.origin.y - displayCGFrame.origin.y),
            width: Double(globalFrame.width),
            height: Double(globalFrame.height)
        )
        let displayBounds = ScreenshotRect(
            x: 0,
            y: 0,
            width: Double(displayCGFrame.width),
            height: Double(displayCGFrame.height)
        )
        let clipped = localRect.intersection(displayBounds)
        guard clipped.width >= 18, clipped.height >= 18 else { return nil }

        // Avoid returning a massive root/screen container larger than 96% of display
        if clipped.width > displayBounds.width * 0.96 && clipped.height > displayBounds.height * 0.96 {
            return nil
        }

        let roleDesc = stringAttribute(element, kAXRoleDescriptionAttribute) ?? stringAttribute(element, kAXRoleAttribute) ?? "界面元素"
        let title = stringAttribute(element, kAXTitleAttribute) ?? ""
        let appName = NSRunningApplication(processIdentifier: pid)?.localizedName ?? roleDesc

        return DetectedWindowInfo(
            id: UInt32(bitPattern: Int32(truncatingIfNeeded: globalFrame.hashValue)),
            ownerName: appName,
            title: title.isEmpty ? roleDesc : title,
            bounds: clipped,
            layer: 1
        )
    }

    private static func frameOf(element: AXUIElement) -> CGRect? {
        var posValue: AnyObject?
        var sizeValue: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let posAX = posValue,
              let sizeAX = sizeValue,
              CFGetTypeID(posAX) == AXValueGetTypeID(),
              CFGetTypeID(sizeAX) == AXValueGetTypeID() else {
            return nil
        }

        var origin = CGPoint.zero
        var size = CGSize.zero
        let okPos = AXValueGetValue(posAX as! AXValue, .cgPoint, &origin)
        let okSize = AXValueGetValue(sizeAX as! AXValue, .cgSize, &size)
        guard okPos && okSize && size.width > 0 && size.height > 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func stringAttribute(_ element: AXUIElement, _ attribute: String) -> String? {
        var val: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &val) == .success else {
            return nil
        }
        return val as? String
    }
}

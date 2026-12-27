import Foundation

public enum ScreenshotImageFormat: String, CaseIterable, Codable, Sendable, Identifiable {
    case png
    case jpeg
    case tiff

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .png: return "PNG（无损透明）"
        case .jpeg: return "JPEG（体积更小）"
        case .tiff: return "TIFF（原始位图）"
        }
    }

    public var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .tiff: return "tiff"
        }
    }
}

public enum ScreenshotColorSpaceOption: String, CaseIterable, Codable, Sendable, Identifiable {
    case sRGB
    case displayP3

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sRGB: return "标准 sRGB（网页/跨设备色值一致）"
        case .displayP3: return "Display P3（Apple 广色域原彩）"
        }
    }

    public var shortTag: String {
        switch self {
        case .sRGB: return "sRGB"
        case .displayP3: return "P3"
        }
    }
}

public enum OCRLanguagePreset: String, CaseIterable, Codable, Sendable, Identifiable {
    case autoChineseEnglish
    case simplifiedChinese
    case traditionalChinese
    case english
    case japanese
    case korean

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .autoChineseEnglish: return "智能中英混排（推荐）"
        case .simplifiedChinese: return "简体中文优先"
        case .traditionalChinese: return "繁体中文优先"
        case .english: return "English 优先"
        case .japanese: return "日本語 / 中英"
        case .korean: return "한국어 / 中英"
        }
    }

    public var visionLanguageCodes: [String] {
        switch self {
        case .autoChineseEnglish:
            return ["zh-Hans", "zh-Hant", "en-US"]
        case .simplifiedChinese:
            return ["zh-Hans", "en-US"]
        case .traditionalChinese:
            return ["zh-Hant", "zh-Hans", "en-US"]
        case .english:
            return ["en-US", "zh-Hans"]
        case .japanese:
            return ["ja-JP", "zh-Hans", "en-US"]
        case .korean:
            return ["ko-KR", "zh-Hans", "en-US"]
        }
    }
}

/// Platform-independent rectangle using top-left origin (x right, y down).
public struct ScreenshotRect: Codable, Sendable, Equatable, Hashable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public static let zero = ScreenshotRect(x: 0, y: 0, width: 0, height: 0)

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { min(x, x + width) }
    public var maxX: Double { max(x, x + width) }
    public var minY: Double { min(y, y + height) }
    public var maxY: Double { max(y, y + height) }
    public var midX: Double { (minX + maxX) / 2 }
    public var midY: Double { (minY + maxY) / 2 }
    public var area: Double { max(0, width) * max(0, height) }
    public var isEmpty: Bool { width <= 0 || height <= 0 }

    public var normalized: ScreenshotRect {
        ScreenshotRect(
            x: minX,
            y: minY,
            width: abs(width),
            height: abs(height)
        )
    }

    public func contains(x px: Double, y py: Double) -> Bool {
        let r = normalized
        return px >= r.minX && px <= r.maxX && py >= r.minY && py <= r.maxY
    }

    public func intersection(_ other: ScreenshotRect) -> ScreenshotRect {
        let a = normalized
        let b = other.normalized
        let ix1 = max(a.minX, b.minX)
        let iy1 = max(a.minY, b.minY)
        let ix2 = min(a.maxX, b.maxX)
        let iy2 = min(a.maxY, b.maxY)
        if ix2 <= ix1 || iy2 <= iy1 {
            return .zero
        }
        return ScreenshotRect(x: ix1, y: iy1, width: ix2 - ix1, height: iy2 - iy1)
    }

    public func clamped(to bounds: ScreenshotRect) -> ScreenshotRect {
        let r = normalized
        let b = bounds.normalized
        let w = min(r.width, b.width)
        let h = min(r.height, b.height)
        let nx = min(max(r.x, b.minX), max(b.minX, b.maxX - w))
        let ny = min(max(r.y, b.minY), max(b.minY, b.maxY - h))
        return ScreenshotRect(x: nx, y: ny, width: w, height: h)
    }
}

public struct DetectedWindowInfo: Sendable, Equatable, Identifiable {
    public let id: UInt32
    public let ownerName: String
    public let title: String
    /// Display-local top-left origin bounds in points.
    public let bounds: ScreenshotRect
    public let layer: Int

    public init(id: UInt32, ownerName: String, title: String, bounds: ScreenshotRect, layer: Int = 0) {
        self.id = id
        self.ownerName = ownerName
        self.title = title
        self.bounds = bounds
        self.layer = layer
    }

    public var displayLabel: String {
        if !title.isEmpty && title != ownerName {
            return "\(ownerName) — \(title)"
        }
        return ownerName.isEmpty ? "窗口" : ownerName
    }
}

public enum WindowHitTestEngine {
    /// Selects the topmost window containing `(x, y)` in display-local coordinates,
    /// clamping its bounds to `displayBounds`. Falls back to `nil` when no eligible window matches.
    public static func hitTest(
        x: Double,
        y: Double,
        windowsFrontToBack: [DetectedWindowInfo],
        displayBounds: ScreenshotRect,
        minimumDimension: Double = 24
    ) -> DetectedWindowInfo? {
        for window in windowsFrontToBack {
            let clipped = window.bounds.intersection(displayBounds)
            guard clipped.width >= minimumDimension, clipped.height >= minimumDimension else {
                continue
            }
            if clipped.contains(x: x, y: y) {
                return DetectedWindowInfo(
                    id: window.id,
                    ownerName: window.ownerName,
                    title: window.title,
                    bounds: clipped,
                    layer: window.layer
                )
            }
        }
        return nil
    }
}

public enum ScreenshotFileNamer {
    public static func defaultFilename(
        prefix: String = "WenBar",
        format: ScreenshotImageFormat,
        date: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let stamp = formatter.string(from: date)
        return "\(prefix)_\(stamp).\(format.fileExtension)"
    }

    public static func uniqueURL(
        in directory: URL,
        prefix: String = "WenBar",
        format: ScreenshotImageFormat,
        date: Date = Date(),
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> URL {
        let baseName = defaultFilename(prefix: prefix, format: format, date: date)
        let ext = format.fileExtension
        let stem = String(baseName.dropLast(ext.count + 1))

        var candidate = directory.appendingPathComponent(baseName)
        if !fileExists(candidate.path) {
            return candidate
        }

        var index = 2
        while index < 10_000 {
            candidate = directory.appendingPathComponent("\(stem)-\(index).\(ext)")
            if !fileExists(candidate.path) {
                return candidate
            }
            index += 1
        }
        return directory.appendingPathComponent("\(stem)-\(UUID().uuidString.prefix(6)).\(ext)")
    }
}

public enum PixelColorFormatter {
    public static func hexString(r: UInt8, g: UInt8, b: UInt8) -> String {
        String(format: "#%02X%02X%02X", r, g, b)
    }

    public static func rgbString(r: UInt8, g: UInt8, b: UInt8) -> String {
        "RGB(\(r), \(g), \(b))"
    }
}

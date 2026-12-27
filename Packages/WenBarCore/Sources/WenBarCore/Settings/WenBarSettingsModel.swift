import Foundation

public struct WorldClockCity: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let timeZoneIdentifier: String

    public init(id: String = UUID().uuidString, name: String, timeZoneIdentifier: String) {
        self.id = id
        self.name = name
        self.timeZoneIdentifier = timeZoneIdentifier
    }

    public static let defaults: [WorldClockCity] = [
        WorldClockCity(id: "shanghai", name: "北京 / 上海", timeZoneIdentifier: "Asia/Shanghai"),
        WorldClockCity(id: "tokyo", name: "东京", timeZoneIdentifier: "Asia/Tokyo"),
        WorldClockCity(id: "london", name: "伦敦", timeZoneIdentifier: "Europe/London"),
        WorldClockCity(id: "newyork", name: "纽约", timeZoneIdentifier: "America/New_York"),
        WorldClockCity(id: "sf", name: "旧金山", timeZoneIdentifier: "America/Los_Angeles")
    ]
}

public enum AppLanguageOption: String, CaseIterable, Codable, Sendable, Identifiable {
    case system
    case zhHans = "zh-Hans"
    case en

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "跟随系统 / System"
        case .zhHans: return "简体中文"
        case .en: return "English"
        }
    }
}

public enum ClockFontWeightOption: String, CaseIterable, Codable, Sendable, Identifiable {
    case regular
    case medium
    case semibold
    case bold

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .regular: return "常规"
        case .medium: return "中等"
        case .semibold: return "半粗"
        case .bold: return "粗体"
        }
    }
}

public struct WenBarSettingsModel: Codable, Sendable, Equatable {
    // Module toggles
    public var enableClockCalendar: Bool
    public var enableDiskManager: Bool
    public var enableArchiveTools: Bool
    public var enableScreenshotOCR: Bool

    // Clock & Calendar
    public var clockFormatTemplate: String
    public var customClockTemplates: [ClockFormatPreset]
    public var clockFontSize: Double
    public var clockFontWeight: ClockFontWeightOption
    public var clockUseMonospacedDigits: Bool
    public var clockShowCalendarIcon: Bool
    public var showCountdownInMenuBar: Bool
    public var showArchiveProgressInMenuBar: Bool
    public var autoSyncHolidays: Bool
    public var worldClockCities: [WorldClockCity]

    // Disk Manager
    public var showStandaloneDiskIcon: Bool
    public var showDisksInMainPopover: Bool
    public var enabledJunkRules: Set<JunkRule>
    public var diskCleanupMode: DiskCleanupMode
    public var skipHeavyDevDirectoriesOnCleanup: Bool
    public var cleanupTimeBudgetSeconds: Int

    // Archive Tools
    public var defaultArchiveFormat: ArchiveFormat
    public var defaultCompressionLevel: CompressionLevel
    public var deleteSourceDSStoreAfterCompress: Bool
    public var trashArchiveAfterExtract: Bool

    // Screenshot & OCR
    public var showStandaloneScreenshotIcon: Bool
    public var screenshotHotkeyKeyCode: UInt32
    public var screenshotHotkeyModifiers: UInt32
    public var ocrHotkeyKeyCode: UInt32
    public var ocrHotkeyModifiers: UInt32
    public var pinClipboardHotkeyKeyCode: UInt32
    public var pinClipboardHotkeyModifiers: UInt32
    public var screenshotFormat: ScreenshotImageFormat
    public var screenshotJPEGQuality: Double
    public var screenshotSaveDirectory: String
    public var screenshotAutoSaveOnCopy: Bool
    public var screenshotPlaySound: Bool
    public var screenshotShowMagnifier: Bool
    public var screenshotRoundedShadow: Bool
    public var screenshotCornerRadius: Double
    public var screenshotColorSpace: ScreenshotColorSpaceOption
    public var enableAXElementSnap: Bool
    public var ocrLanguagePreset: OCRLanguagePreset
    public var ocrRecognitionMode: OCRRecognitionMode
    public var ocrPreprocessUpscale: Bool
    public var ocrAutoCopyResult: Bool
    public var ocrSmartMergeLines: Bool
    public var ocrShowResultWindow: Bool
    public var ocrCustomProviderEnabled: Bool
    public var ocrCustomEndpoint: String
    public var ocrCustomAPIKey: String
    public var ocrCustomModel: String

    // System & Hotkey
    public var language: AppLanguageOption
    public var hotkeyKeyCode: UInt32
    public var hotkeyModifiers: UInt32
    public var hasCompletedOnboarding: Bool
    public var autoCheckUpdates: Bool

    public init(
        enableClockCalendar: Bool = true,
        enableDiskManager: Bool = true,
        enableArchiveTools: Bool = true,
        enableScreenshotOCR: Bool = true,
        clockFormatTemplate: String = "MM/dd EEE HH:mm",
        customClockTemplates: [ClockFormatPreset] = [],
        clockFontSize: Double = 13,
        clockFontWeight: ClockFontWeightOption = .regular,
        clockUseMonospacedDigits: Bool = true,
        clockShowCalendarIcon: Bool = false,
        showCountdownInMenuBar: Bool = true,
        showArchiveProgressInMenuBar: Bool = true,
        autoSyncHolidays: Bool = true,
        worldClockCities: [WorldClockCity] = WorldClockCity.defaults,
        showStandaloneDiskIcon: Bool = true,
        showDisksInMainPopover: Bool = true,
        enabledJunkRules: Set<JunkRule> = Set(JunkRule.allCases),
        diskCleanupMode: DiskCleanupMode = .smartFast,
        skipHeavyDevDirectoriesOnCleanup: Bool = true,
        cleanupTimeBudgetSeconds: Int = 0,
        defaultArchiveFormat: ArchiveFormat = .zip,
        defaultCompressionLevel: CompressionLevel = .normal,
        deleteSourceDSStoreAfterCompress: Bool = true,
        trashArchiveAfterExtract: Bool = false,
        showStandaloneScreenshotIcon: Bool = true,
        screenshotHotkeyKeyCode: UInt32 = 0, // kVK_ANSI_A
        screenshotHotkeyModifiers: UInt32 = 2048, // optionKey
        ocrHotkeyKeyCode: UInt32 = 1, // kVK_ANSI_S
        ocrHotkeyModifiers: UInt32 = 2048, // optionKey
        pinClipboardHotkeyKeyCode: UInt32 = 35, // kVK_ANSI_P
        pinClipboardHotkeyModifiers: UInt32 = 2048, // optionKey
        screenshotFormat: ScreenshotImageFormat = .png,
        screenshotJPEGQuality: Double = 0.9,
        screenshotSaveDirectory: String = "",
        screenshotAutoSaveOnCopy: Bool = false,
        screenshotPlaySound: Bool = true,
        screenshotShowMagnifier: Bool = true,
        screenshotRoundedShadow: Bool = false,
        screenshotCornerRadius: Double = 12,
        screenshotColorSpace: ScreenshotColorSpaceOption = .sRGB,
        enableAXElementSnap: Bool = false,
        ocrLanguagePreset: OCRLanguagePreset = .autoChineseEnglish,
        ocrRecognitionMode: OCRRecognitionMode = .document,
        ocrPreprocessUpscale: Bool = true,
        ocrAutoCopyResult: Bool = true,
        ocrSmartMergeLines: Bool = false,
        ocrShowResultWindow: Bool = true,
        ocrCustomProviderEnabled: Bool = false,
        ocrCustomEndpoint: String = "",
        ocrCustomAPIKey: String = "",
        ocrCustomModel: String = "",
        language: AppLanguageOption = .system,
        hotkeyKeyCode: UInt32 = 49, // kVK_Space
        hotkeyModifiers: UInt32 = 2048, // optionKey
        hasCompletedOnboarding: Bool = false,
        autoCheckUpdates: Bool = true
    ) {
        self.enableClockCalendar = enableClockCalendar
        self.enableDiskManager = enableDiskManager
        self.enableArchiveTools = enableArchiveTools
        self.enableScreenshotOCR = enableScreenshotOCR
        self.clockFormatTemplate = clockFormatTemplate
        self.customClockTemplates = customClockTemplates
        self.clockFontSize = clockFontSize
        self.clockFontWeight = clockFontWeight
        self.clockUseMonospacedDigits = clockUseMonospacedDigits
        self.clockShowCalendarIcon = clockShowCalendarIcon
        self.showCountdownInMenuBar = showCountdownInMenuBar
        self.showArchiveProgressInMenuBar = showArchiveProgressInMenuBar
        self.autoSyncHolidays = autoSyncHolidays
        self.worldClockCities = worldClockCities
        self.showStandaloneDiskIcon = showStandaloneDiskIcon
        self.showDisksInMainPopover = showDisksInMainPopover
        self.enabledJunkRules = enabledJunkRules
        self.diskCleanupMode = diskCleanupMode
        self.skipHeavyDevDirectoriesOnCleanup = skipHeavyDevDirectoriesOnCleanup
        self.cleanupTimeBudgetSeconds = cleanupTimeBudgetSeconds
        self.defaultArchiveFormat = defaultArchiveFormat
        self.defaultCompressionLevel = defaultCompressionLevel
        self.deleteSourceDSStoreAfterCompress = deleteSourceDSStoreAfterCompress
        self.trashArchiveAfterExtract = trashArchiveAfterExtract
        self.showStandaloneScreenshotIcon = showStandaloneScreenshotIcon
        self.screenshotHotkeyKeyCode = screenshotHotkeyKeyCode
        self.screenshotHotkeyModifiers = screenshotHotkeyModifiers
        self.ocrHotkeyKeyCode = ocrHotkeyKeyCode
        self.ocrHotkeyModifiers = ocrHotkeyModifiers
        self.pinClipboardHotkeyKeyCode = pinClipboardHotkeyKeyCode
        self.pinClipboardHotkeyModifiers = pinClipboardHotkeyModifiers
        self.screenshotFormat = screenshotFormat
        self.screenshotJPEGQuality = screenshotJPEGQuality
        self.screenshotSaveDirectory = screenshotSaveDirectory
        self.screenshotAutoSaveOnCopy = screenshotAutoSaveOnCopy
        self.screenshotPlaySound = screenshotPlaySound
        self.screenshotShowMagnifier = screenshotShowMagnifier
        self.screenshotRoundedShadow = screenshotRoundedShadow
        self.screenshotCornerRadius = screenshotCornerRadius
        self.screenshotColorSpace = screenshotColorSpace
        self.enableAXElementSnap = enableAXElementSnap
        self.ocrLanguagePreset = ocrLanguagePreset
        self.ocrRecognitionMode = ocrRecognitionMode
        self.ocrPreprocessUpscale = ocrPreprocessUpscale
        self.ocrAutoCopyResult = ocrAutoCopyResult
        self.ocrSmartMergeLines = ocrSmartMergeLines
        self.ocrShowResultWindow = ocrShowResultWindow
        self.ocrCustomProviderEnabled = ocrCustomProviderEnabled
        self.ocrCustomEndpoint = ocrCustomEndpoint
        self.ocrCustomAPIKey = ocrCustomAPIKey
        self.ocrCustomModel = ocrCustomModel
        self.language = language
        self.hotkeyKeyCode = hotkeyKeyCode
        self.hotkeyModifiers = hotkeyModifiers
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.autoCheckUpdates = autoCheckUpdates
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WenBarSettingsModel()
        enableClockCalendar = try c.decodeIfPresent(Bool.self, forKey: .enableClockCalendar) ?? d.enableClockCalendar
        enableDiskManager = try c.decodeIfPresent(Bool.self, forKey: .enableDiskManager) ?? d.enableDiskManager
        enableArchiveTools = try c.decodeIfPresent(Bool.self, forKey: .enableArchiveTools) ?? d.enableArchiveTools
        enableScreenshotOCR = try c.decodeIfPresent(Bool.self, forKey: .enableScreenshotOCR) ?? d.enableScreenshotOCR
        clockFormatTemplate = try c.decodeIfPresent(String.self, forKey: .clockFormatTemplate) ?? d.clockFormatTemplate
        customClockTemplates = try c.decodeIfPresent([ClockFormatPreset].self, forKey: .customClockTemplates) ?? d.customClockTemplates
        clockFontSize = try c.decodeIfPresent(Double.self, forKey: .clockFontSize) ?? d.clockFontSize
        clockFontWeight = try c.decodeIfPresent(ClockFontWeightOption.self, forKey: .clockFontWeight) ?? d.clockFontWeight
        clockUseMonospacedDigits = try c.decodeIfPresent(Bool.self, forKey: .clockUseMonospacedDigits) ?? d.clockUseMonospacedDigits
        clockShowCalendarIcon = try c.decodeIfPresent(Bool.self, forKey: .clockShowCalendarIcon) ?? d.clockShowCalendarIcon
        showCountdownInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .showCountdownInMenuBar) ?? d.showCountdownInMenuBar
        showArchiveProgressInMenuBar = try c.decodeIfPresent(Bool.self, forKey: .showArchiveProgressInMenuBar) ?? d.showArchiveProgressInMenuBar
        autoSyncHolidays = try c.decodeIfPresent(Bool.self, forKey: .autoSyncHolidays) ?? d.autoSyncHolidays
        worldClockCities = try c.decodeIfPresent([WorldClockCity].self, forKey: .worldClockCities) ?? d.worldClockCities
        showStandaloneDiskIcon = try c.decodeIfPresent(Bool.self, forKey: .showStandaloneDiskIcon) ?? d.showStandaloneDiskIcon
        showDisksInMainPopover = try c.decodeIfPresent(Bool.self, forKey: .showDisksInMainPopover) ?? d.showDisksInMainPopover
        enabledJunkRules = try c.decodeIfPresent(Set<JunkRule>.self, forKey: .enabledJunkRules) ?? d.enabledJunkRules
        diskCleanupMode = try c.decodeIfPresent(DiskCleanupMode.self, forKey: .diskCleanupMode) ?? d.diskCleanupMode
        skipHeavyDevDirectoriesOnCleanup = try c.decodeIfPresent(Bool.self, forKey: .skipHeavyDevDirectoriesOnCleanup) ?? d.skipHeavyDevDirectoriesOnCleanup
        cleanupTimeBudgetSeconds = try c.decodeIfPresent(Int.self, forKey: .cleanupTimeBudgetSeconds) ?? d.cleanupTimeBudgetSeconds
        defaultArchiveFormat = try c.decodeIfPresent(ArchiveFormat.self, forKey: .defaultArchiveFormat) ?? d.defaultArchiveFormat
        defaultCompressionLevel = try c.decodeIfPresent(CompressionLevel.self, forKey: .defaultCompressionLevel) ?? d.defaultCompressionLevel
        deleteSourceDSStoreAfterCompress = try c.decodeIfPresent(Bool.self, forKey: .deleteSourceDSStoreAfterCompress) ?? d.deleteSourceDSStoreAfterCompress
        trashArchiveAfterExtract = try c.decodeIfPresent(Bool.self, forKey: .trashArchiveAfterExtract) ?? d.trashArchiveAfterExtract
        showStandaloneScreenshotIcon = try c.decodeIfPresent(Bool.self, forKey: .showStandaloneScreenshotIcon) ?? d.showStandaloneScreenshotIcon
        screenshotHotkeyKeyCode = try c.decodeIfPresent(UInt32.self, forKey: .screenshotHotkeyKeyCode) ?? d.screenshotHotkeyKeyCode
        screenshotHotkeyModifiers = try c.decodeIfPresent(UInt32.self, forKey: .screenshotHotkeyModifiers) ?? d.screenshotHotkeyModifiers
        ocrHotkeyKeyCode = try c.decodeIfPresent(UInt32.self, forKey: .ocrHotkeyKeyCode) ?? d.ocrHotkeyKeyCode
        ocrHotkeyModifiers = try c.decodeIfPresent(UInt32.self, forKey: .ocrHotkeyModifiers) ?? d.ocrHotkeyModifiers
        pinClipboardHotkeyKeyCode = try c.decodeIfPresent(UInt32.self, forKey: .pinClipboardHotkeyKeyCode) ?? d.pinClipboardHotkeyKeyCode
        pinClipboardHotkeyModifiers = try c.decodeIfPresent(UInt32.self, forKey: .pinClipboardHotkeyModifiers) ?? d.pinClipboardHotkeyModifiers
        screenshotFormat = try c.decodeIfPresent(ScreenshotImageFormat.self, forKey: .screenshotFormat) ?? d.screenshotFormat
        screenshotJPEGQuality = try c.decodeIfPresent(Double.self, forKey: .screenshotJPEGQuality) ?? d.screenshotJPEGQuality
        screenshotSaveDirectory = try c.decodeIfPresent(String.self, forKey: .screenshotSaveDirectory) ?? d.screenshotSaveDirectory
        screenshotAutoSaveOnCopy = try c.decodeIfPresent(Bool.self, forKey: .screenshotAutoSaveOnCopy) ?? d.screenshotAutoSaveOnCopy
        screenshotPlaySound = try c.decodeIfPresent(Bool.self, forKey: .screenshotPlaySound) ?? d.screenshotPlaySound
        screenshotShowMagnifier = try c.decodeIfPresent(Bool.self, forKey: .screenshotShowMagnifier) ?? d.screenshotShowMagnifier
        screenshotRoundedShadow = try c.decodeIfPresent(Bool.self, forKey: .screenshotRoundedShadow) ?? d.screenshotRoundedShadow
        screenshotCornerRadius = try c.decodeIfPresent(Double.self, forKey: .screenshotCornerRadius) ?? d.screenshotCornerRadius
        screenshotColorSpace = try c.decodeIfPresent(ScreenshotColorSpaceOption.self, forKey: .screenshotColorSpace) ?? d.screenshotColorSpace
        enableAXElementSnap = try c.decodeIfPresent(Bool.self, forKey: .enableAXElementSnap) ?? d.enableAXElementSnap
        ocrLanguagePreset = try c.decodeIfPresent(OCRLanguagePreset.self, forKey: .ocrLanguagePreset) ?? d.ocrLanguagePreset
        ocrRecognitionMode = try c.decodeIfPresent(OCRRecognitionMode.self, forKey: .ocrRecognitionMode) ?? d.ocrRecognitionMode
        ocrPreprocessUpscale = try c.decodeIfPresent(Bool.self, forKey: .ocrPreprocessUpscale) ?? d.ocrPreprocessUpscale
        ocrAutoCopyResult = try c.decodeIfPresent(Bool.self, forKey: .ocrAutoCopyResult) ?? d.ocrAutoCopyResult
        ocrSmartMergeLines = try c.decodeIfPresent(Bool.self, forKey: .ocrSmartMergeLines) ?? d.ocrSmartMergeLines
        ocrShowResultWindow = try c.decodeIfPresent(Bool.self, forKey: .ocrShowResultWindow) ?? d.ocrShowResultWindow
        ocrCustomProviderEnabled = try c.decodeIfPresent(Bool.self, forKey: .ocrCustomProviderEnabled) ?? d.ocrCustomProviderEnabled
        ocrCustomEndpoint = try c.decodeIfPresent(String.self, forKey: .ocrCustomEndpoint) ?? d.ocrCustomEndpoint
        ocrCustomAPIKey = try c.decodeIfPresent(String.self, forKey: .ocrCustomAPIKey) ?? d.ocrCustomAPIKey
        ocrCustomModel = try c.decodeIfPresent(String.self, forKey: .ocrCustomModel) ?? d.ocrCustomModel
        language = try c.decodeIfPresent(AppLanguageOption.self, forKey: .language) ?? d.language
        hotkeyKeyCode = try c.decodeIfPresent(UInt32.self, forKey: .hotkeyKeyCode) ?? d.hotkeyKeyCode
        hotkeyModifiers = try c.decodeIfPresent(UInt32.self, forKey: .hotkeyModifiers) ?? d.hotkeyModifiers
        hasCompletedOnboarding = try c.decodeIfPresent(Bool.self, forKey: .hasCompletedOnboarding) ?? d.hasCompletedOnboarding
        autoCheckUpdates = try c.decodeIfPresent(Bool.self, forKey: .autoCheckUpdates) ?? d.autoCheckUpdates
    }
}

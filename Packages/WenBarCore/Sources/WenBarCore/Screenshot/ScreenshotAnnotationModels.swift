import Foundation

public enum AnnotationTool: String, CaseIterable, Codable, Sendable, Identifiable {
    case select
    case rectangle
    case ellipse
    case arrow
    case line
    case pen
    case highlighter
    case mosaic
    case text
    case stepNumber

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .select: return "选择 / 移动"
        case .rectangle: return "矩形"
        case .ellipse: return "椭圆"
        case .arrow: return "箭头"
        case .line: return "直线"
        case .pen: return "画笔"
        case .highlighter: return "荧光笔"
        case .mosaic: return "马赛克"
        case .text: return "文字"
        case .stepNumber: return "序号"
        }
    }

    public var supportsFill: Bool {
        self == .rectangle || self == .ellipse
    }

    public var isDrawingTool: Bool {
        self != .select
    }
}

public struct AnnotationColor: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let r: Double
    public let g: Double
    public let b: Double
    public let a: Double

    public init(id: String, name: String, r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.id = id
        self.name = name
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public static let red = AnnotationColor(id: "red", name: "红", r: 0.96, g: 0.24, b: 0.22)
    public static let orange = AnnotationColor(id: "orange", name: "橙", r: 1.00, g: 0.56, b: 0.14)
    public static let yellow = AnnotationColor(id: "yellow", name: "黄", r: 0.99, g: 0.80, b: 0.14)
    public static let green = AnnotationColor(id: "green", name: "绿", r: 0.20, g: 0.78, b: 0.35)
    public static let blue = AnnotationColor(id: "blue", name: "蓝", r: 0.08, g: 0.52, b: 1.00)
    public static let purple = AnnotationColor(id: "purple", name: "紫", r: 0.69, g: 0.32, b: 0.87)
    public static let white = AnnotationColor(id: "white", name: "白", r: 1.00, g: 1.00, b: 1.00)
    public static let black = AnnotationColor(id: "black", name: "黑", r: 0.12, g: 0.12, b: 0.14)

    public static let palette: [AnnotationColor] = [
        .red, .orange, .yellow, .green, .blue, .purple, .white, .black
    ]
}

public enum AnnotationStrokeSize: String, CaseIterable, Codable, Sendable, Identifiable {
    case small
    case medium
    case large

    public var id: String { rawValue }

    public var lineWidth: Double {
        switch self {
        case .small: return 2.5
        case .medium: return 4.5
        case .large: return 8.0
        }
    }

    public var fontSize: Double {
        switch self {
        case .small: return 15
        case .medium: return 20
        case .large: return 28
        }
    }

    public var highlighterWidth: Double {
        switch self {
        case .small: return 14
        case .medium: return 22
        case .large: return 32
        }
    }

    public var mosaicBlockSize: Double {
        switch self {
        case .small: return 8
        case .medium: return 14
        case .large: return 22
        }
    }

    public var stepRadius: Double {
        switch self {
        case .small: return 11
        case .medium: return 14
        case .large: return 18
        }
    }
}

public struct AnnotationPoint: Codable, Sendable, Equatable, Hashable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public func distance(to other: AnnotationPoint) -> Double {
        hypot(other.x - x, other.y - y)
    }

    public func translated(dx: Double, dy: Double) -> AnnotationPoint {
        AnnotationPoint(x: x + dx, y: y + dy)
    }
}

public struct AnnotationItem: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var tool: AnnotationTool
    public var color: AnnotationColor
    public var strokeSize: AnnotationStrokeSize
    public var filled: Bool
    public var startPoint: AnnotationPoint
    public var endPoint: AnnotationPoint
    public var points: [AnnotationPoint]
    public var text: String
    public var stepIndex: Int

    public init(
        id: UUID = UUID(),
        tool: AnnotationTool,
        color: AnnotationColor,
        strokeSize: AnnotationStrokeSize,
        filled: Bool = false,
        startPoint: AnnotationPoint,
        endPoint: AnnotationPoint,
        points: [AnnotationPoint] = [],
        text: String = "",
        stepIndex: Int = 1
    ) {
        self.id = id
        self.tool = tool
        self.color = color
        self.strokeSize = strokeSize
        self.filled = filled
        self.startPoint = startPoint
        self.endPoint = endPoint
        self.points = points
        self.text = text
        self.stepIndex = stepIndex
    }

    public var boundingRect: ScreenshotRect {
        switch tool {
        case .pen, .highlighter, .mosaic:
            guard !points.isEmpty else {
                return ScreenshotRect(
                    x: startPoint.x,
                    y: startPoint.y,
                    width: endPoint.x - startPoint.x,
                    height: endPoint.y - startPoint.y
                ).normalized
            }
            let xs = points.map(\.x)
            let ys = points.map(\.y)
            let minX = xs.min() ?? startPoint.x
            let maxX = xs.max() ?? endPoint.x
            let minY = ys.min() ?? startPoint.y
            let maxY = ys.max() ?? endPoint.y
            return ScreenshotRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)

        case .stepNumber:
            let r = strokeSize.stepRadius
            return ScreenshotRect(x: startPoint.x - r, y: startPoint.y - r, width: r * 2, height: r * 2)

        case .text:
            let fs = strokeSize.fontSize
            let lines = max(1, text.components(separatedBy: .newlines).count)
            let maxChars = text.components(separatedBy: .newlines).map(\.count).max() ?? 1
            let estWidth = max(44.0, Double(maxChars) * fs * 0.85)
            let estHeight = Double(lines) * (fs * 1.35)
            return ScreenshotRect(x: startPoint.x, y: startPoint.y, width: estWidth, height: estHeight)

        default:
            return ScreenshotRect(
                x: startPoint.x,
                y: startPoint.y,
                width: endPoint.x - startPoint.x,
                height: endPoint.y - startPoint.y
            ).normalized
        }
    }

    public func translated(dx: Double, dy: Double) -> AnnotationItem {
        var copy = self
        copy.startPoint = startPoint.translated(dx: dx, dy: dy)
        copy.endPoint = endPoint.translated(dx: dx, dy: dy)
        if !points.isEmpty {
            copy.points = points.map { $0.translated(dx: dx, dy: dy) }
        }
        return copy
    }

    public func hitTest(x: Double, y: Double, tolerance: Double = 8.0) -> Bool {
        let p = AnnotationPoint(x: x, y: y)
        let pad = max(tolerance, strokeSize.lineWidth * 0.8)

        switch tool {
        case .select:
            return false

        case .rectangle:
            let r = boundingRect
            let outer = ScreenshotRect(x: r.x - pad, y: r.y - pad, width: r.width + pad * 2, height: r.height + pad * 2)
            guard outer.contains(x: x, y: y) else { return false }
            if filled { return true }
            let inner = ScreenshotRect(x: r.x + pad, y: r.y + pad, width: max(0, r.width - pad * 2), height: max(0, r.height - pad * 2))
            return inner.isEmpty || !inner.contains(x: x, y: y)

        case .ellipse:
            let r = boundingRect
            guard r.width > 1, r.height > 1 else { return false }
            let rx = r.width * 0.5
            let ry = r.height * 0.5
            let dx = (x - r.midX) / max(1, rx)
            let dy = (y - r.midY) / max(1, ry)
            let normDist = hypot(dx, dy)
            if filled {
                return normDist <= 1.0 + (pad / max(1, min(rx, ry)))
            }
            let radialTol = pad / max(1, min(rx, ry))
            return abs(normDist - 1.0) <= max(0.14, radialTol)

        case .line, .arrow:
            return Self.distanceFromPoint(p, toSegment: startPoint, endPoint) <= max(pad, 10.0)

        case .pen, .highlighter, .mosaic:
            let strokeTol: Double
            switch tool {
            case .highlighter: strokeTol = max(pad, strokeSize.highlighterWidth * 0.6)
            case .mosaic: strokeTol = max(pad, strokeSize.mosaicBlockSize * 1.2)
            default: strokeTol = max(pad, 9.0)
            }
            if points.count >= 2 {
                for i in 1..<points.count {
                    if Self.distanceFromPoint(p, toSegment: points[i - 1], points[i]) <= strokeTol {
                        return true
                    }
                }
                return false
            }
            let r = boundingRect
            return ScreenshotRect(x: r.x - pad, y: r.y - pad, width: r.width + pad * 2, height: r.height + pad * 2)
                .contains(x: x, y: y)

        case .stepNumber:
            return startPoint.distance(to: p) <= strokeSize.stepRadius + 6.0

        case .text:
            let r = boundingRect
            return ScreenshotRect(x: r.x - 6, y: r.y - 6, width: r.width + 12, height: r.height + 12)
                .contains(x: x, y: y)
        }
    }

    private static func distanceFromPoint(_ p: AnnotationPoint, toSegment a: AnnotationPoint, _ b: AnnotationPoint) -> Double {
        let vx = b.x - a.x
        let vy = b.y - a.y
        let lenSq = vx * vx + vy * vy
        if lenSq <= 0.0001 {
            return p.distance(to: a)
        }
        let t = max(0, min(1, ((p.x - a.x) * vx + (p.y - a.y) * vy) / lenSq))
        let proj = AnnotationPoint(x: a.x + t * vx, y: a.y + t * vy)
        return p.distance(to: proj)
    }
}

/// Snapshot-backed undo/redo document supporting create, move, edit, and delete of vector annotations.
public struct AnnotationDocument: Sendable, Equatable {
    public private(set) var items: [AnnotationItem] = []
    private var undoSnapshots: [[AnnotationItem]] = []
    private var redoSnapshots: [[AnnotationItem]] = []

    public init(items: [AnnotationItem] = []) {
        self.items = items
    }

    public var canUndo: Bool { !undoSnapshots.isEmpty }
    public var canRedo: Bool { !redoSnapshots.isEmpty }

    public mutating func append(_ item: AnnotationItem) {
        pushUndoSnapshot()
        items.append(item)
    }

    @discardableResult
    public mutating func update(id: UUID, recordUndo: Bool = true, transform: (inout AnnotationItem) -> Void) -> Bool {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return false }
        if recordUndo {
            pushUndoSnapshot()
        }
        transform(&items[idx])
        return true
    }

    /// Commits a pre-recorded snapshot (used after interactive drag moves so the entire drag is one undo step).
    public mutating func commitExternalSnapshot(previousItems: [AnnotationItem]) {
        guard previousItems != items else { return }
        undoSnapshots.append(previousItems)
        redoSnapshots.removeAll()
    }

    @discardableResult
    public mutating func remove(id: UUID) -> AnnotationItem? {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return nil }
        pushUndoSnapshot()
        return items.remove(at: idx)
    }

    public func hitTestTopmost(x: Double, y: Double, tolerance: Double = 8.0) -> AnnotationItem? {
        for item in items.reversed() {
            if item.hitTest(x: x, y: y, tolerance: tolerance) {
                return item
            }
        }
        return nil
    }

    @discardableResult
    public mutating func undo() -> [AnnotationItem]? {
        guard let previous = undoSnapshots.popLast() else { return nil }
        redoSnapshots.append(items)
        items = previous
        return items
    }

    @discardableResult
    public mutating func redo() -> [AnnotationItem]? {
        guard let next = redoSnapshots.popLast() else { return nil }
        undoSnapshots.append(items)
        items = next
        return items
    }

    public mutating func clear() {
        items.removeAll()
        undoSnapshots.removeAll()
        redoSnapshots.removeAll()
    }

    public func nextStepNumber() -> Int {
        let maxIndex = items
            .filter { $0.tool == .stepNumber }
            .map(\.stepIndex)
            .max() ?? 0
        return maxIndex + 1
    }

    private mutating func pushUndoSnapshot() {
        undoSnapshots.append(items)
        redoSnapshots.removeAll()
    }
}

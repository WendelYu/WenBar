import SwiftUI
import WenBarCore

@MainActor
@Observable
final class CaptureToolbarState {
    var activeTool: AnnotationTool = .select
    var selectedColor: AnnotationColor = .red
    var strokeSize: AnnotationStrokeSize = .medium
    var fillShape: Bool = false
    var applyRoundedShadow: Bool
    var canUndo: Bool = false
    var canRedo: Bool = false
    var hasSelectedAnnotation: Bool = false
    var hoveredDescription: String?

    init(applyRoundedShadow: Bool) {
        self.applyRoundedShadow = applyRoundedShadow
    }
}

struct CaptureToolbarActions {
    let onToolChanged: (AnnotationTool) -> Void
    let onDeleteSelected: () -> Void
    let onUndo: () -> Void
    let onRedo: () -> Void
    let onScrollCapture: () -> Void
    let onOCR: () -> Void
    let onPin: () -> Void
    let onSave: () -> Void
    let onCopy: () -> Void
    let onCancel: () -> Void
}

struct CaptureToolbarView: View {
    @Bindable var state: CaptureToolbarState
    let actions: CaptureToolbarActions

    private static let drawingTools: [(tool: AnnotationTool, icon: String, label: String, desc: String)] = [
        (.rectangle, "rectangle", "矩形", "矩形框标注 — 按住 Shift 画正方形，支持描边/填充"),
        (.ellipse, "circle", "椭圆", "椭圆 / 圆形标注 — 按住 Shift 画正圆"),
        (.arrow, "arrow.up.right", "箭头", "指向箭头标注 — 按住 Shift 锁定 45° 方向"),
        (.line, "line.diagonal", "直线", "直线标注 — 按住 Shift 锁定水平 / 垂直 / 45°"),
        (.pen, "pencil.tip", "画笔", "自由画笔涂鸦"),
        (.highlighter, "highlighter", "荧光", "半透明荧光笔重点高亮"),
        (.mosaic, "checkerboard.rectangle", "马赛克", "马赛克打码 — 涂抹遮挡敏感文字或隐私信息"),
        (.text, "textformat", "文字", "文字标注 — 点击输入，回车确认，选定后可双击重编"),
        (.stepNumber, "1.circle", "序号", "序号气泡（1, 2, 3…）— 点击依次放置步骤编号")
    ]

    private let defaultHint = "悬停按钮查看功能说明 · Enter/双击复制 · L 长截图 · O 识字 · T 贴图 · 右键重选"

    var body: some View {
        VStack(alignment: .trailing, spacing: 5) {
            primaryBar

            if state.activeTool.isDrawingTool {
                secondaryOptionsBar
            }

            // Fixed-height instant hover description bar (never hidden behind .screenSaver overlay window)
            hoverHintStrip
        }
        .fixedSize()
    }

    private var primaryBar: some View {
        HStack(spacing: 2) {
            labeledToolButton(
                icon: "cursorarrow",
                label: "选择",
                description: "选择与编辑标注 (V) — 点击选中标注拖动移动、Delete 删除、双击改字",
                isSelected: state.activeTool == .select
            ) {
                state.activeTool = .select
                actions.onToolChanged(.select)
            }

            ForEach(Self.drawingTools, id: \.tool) { entry in
                labeledToolButton(
                    icon: entry.icon,
                    label: entry.label,
                    description: entry.desc,
                    isSelected: state.activeTool == entry.tool
                ) {
                    let next: AnnotationTool = (state.activeTool == entry.tool) ? .select : entry.tool
                    state.activeTool = next
                    actions.onToolChanged(next)
                }
            }

            barDivider

            if state.hasSelectedAnnotation {
                labeledToolButton(
                    icon: "trash",
                    label: "删除",
                    description: "删除当前选中的标注对象 (Delete)",
                    accentColor: .red
                ) {
                    actions.onDeleteSelected()
                }
            }

            labeledToolButton(
                icon: "arrow.uturn.backward",
                label: "撤销",
                description: "撤销上一步标注操作 (⌘Z)",
                isDisabled: !state.canUndo
            ) {
                actions.onUndo()
            }

            labeledToolButton(
                icon: "arrow.uturn.forward",
                label: "重做",
                description: "恢复已撤销的标注操作 (⇧⌘Z)",
                isDisabled: !state.canRedo
            ) {
                actions.onRedo()
            }

            barDivider

            labeledToolButton(
                icon: "sparkles.rectangle.stack",
                label: "圆角",
                description: state.applyRoundedShadow
                    ? "圆角阴影美化（已开启）— 复制或保存时自动添加圆角与立体阴影"
                    : "圆角阴影美化 — 为导出的截图增加圆角与柔和阴影",
                isSelected: state.applyRoundedShadow,
                accentColor: .purple
            ) {
                state.applyRoundedShadow.toggle()
            }

            labeledToolButton(
                icon: "arrow.up.and.down.text.horizontal",
                label: "长截图",
                description: "开始滚动长截图 (L) — 以当前选区进入实时流式拼接，滚轮向下即自动接长图",
                iconTint: .teal,
                accentColor: .teal
            ) {
                actions.onScrollCapture()
            }

            labeledToolButton(
                icon: "text.viewfinder",
                label: "OCR",
                description: "极速离线 OCR 识字 (O) — 支持文档/代码/表格模式与二维码识别",
                iconTint: .cyan,
                accentColor: .cyan
            ) {
                actions.onOCR()
            }

            labeledToolButton(
                icon: "pin.fill",
                label: "贴图",
                description: "桌面置顶贴图 (T / ⌘P) — 悬浮固定在屏幕最前，支持滚轮缩放与调透明度",
                iconTint: .orange,
                accentColor: .orange
            ) {
                actions.onPin()
            }

            labeledToolButton(
                icon: "square.and.arrow.down",
                label: "保存",
                description: "保存截图到本地文件 (⌘S)",
                iconTint: .white
            ) {
                actions.onSave()
            }

            barDivider

            labeledToolButton(
                icon: "xmark",
                label: "取消",
                description: "退出当前截图 (Esc)",
                iconTint: .white.opacity(0.8)
            ) {
                actions.onCancel()
            }

            Button {
                actions.onCopy()
            } label: {
                VStack(spacing: 2) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .bold))
                    Text("复制")
                        .font(.system(size: 9.5, weight: .semibold))
                }
                .foregroundStyle(.white)
                .frame(width: 42, height: 38)
                .background(Color.green.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                state.hoveredDescription = hovering ? "复制截图到剪贴板并完成 (Enter / ⌘C / 双击选区)" : nil
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(toolbarBackground)
    }

    private var secondaryOptionsBar: some View {
        HStack(spacing: 8) {
            Text(state.activeTool == .mosaic ? "马赛克粒度" : "粗细 / 字号")
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.68))

            HStack(spacing: 5) {
                sizeDot(size: .small, diameter: 6, tip: "小号粗细 / 字号")
                sizeDot(size: .medium, diameter: 9, tip: "中号粗细 / 字号")
                sizeDot(size: .large, diameter: 12, tip: "大号粗细 / 字号")
            }

            if state.activeTool != .mosaic {
                barDivider

                HStack(spacing: 5) {
                    ForEach(AnnotationColor.palette) { preset in
                        let selected = state.selectedColor.id == preset.id
                        Button {
                            state.selectedColor = preset
                        } label: {
                            Circle()
                                .fill(Color(red: preset.r, green: preset.g, blue: preset.b))
                                .frame(width: 15, height: 15)
                                .overlay(
                                    Circle()
                                        .strokeBorder(
                                            selected ? Color.white : Color.white.opacity(0.32),
                                            lineWidth: selected ? 2.2 : 0.8
                                        )
                                )
                                .scaleEffect(selected ? 1.15 : 1.0)
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            state.hoveredDescription = hovering ? "标注颜色：\(preset.name)" : nil
                        }
                    }
                }
            }

            if state.activeTool.supportsFill {
                barDivider

                Button {
                    state.fillShape.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: state.fillShape ? "square.fill" : "square")
                            .font(.system(size: 11))
                        Text(state.fillShape ? "半透明填充" : "仅描边")
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(state.fillShape ? Color.accentColor.opacity(0.5) : Color.white.opacity(0.12))
                    )
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    state.hoveredDescription = hovering ? "切换空心描边与半透明背景填充" : nil
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(toolbarBackground)
    }

    private var hoverHintStrip: some View {
        HStack(spacing: 5) {
            Image(systemName: state.hoveredDescription != nil ? "sparkles" : "info.circle")
                .font(.system(size: 10))
                .foregroundStyle(state.hoveredDescription != nil ? Color.cyan : Color.white.opacity(0.55))
            Text(state.hoveredDescription ?? defaultHint)
                .font(.system(size: 10.5, weight: state.hoveredDescription != nil ? .medium : .regular))
                .foregroundStyle(state.hoveredDescription != nil ? Color.white : Color.white.opacity(0.72))
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .frame(height: 22)
        .background(
            Capsule()
                .fill(Color(nsColor: NSColor(calibratedWhite: 0.08, alpha: 0.88)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
        )
    }

    private func labeledToolButton(
        icon: String,
        label: String,
        description: String,
        isSelected: Bool = false,
        isDisabled: Bool = false,
        iconTint: Color? = nil,
        accentColor: Color = .accentColor,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(
                        isDisabled
                            ? Color.white.opacity(0.26)
                            : (isSelected ? Color.white : (iconTint ?? Color.white.opacity(0.92)))
                    )
                Text(label)
                    .font(.system(size: 9.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(
                        isDisabled
                            ? Color.white.opacity(0.26)
                            : (isSelected ? Color.white : Color.white.opacity(0.78))
                    )
                    .lineLimit(1)
            }
            .frame(minWidth: 34, maxWidth: 42, minHeight: 38, maxHeight: 38)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? accentColor : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering in
            state.hoveredDescription = hovering ? description : nil
        }
    }

    private func sizeDot(size: AnnotationStrokeSize, diameter: CGFloat, tip: String) -> some View {
        let selected = state.strokeSize == size
        return Button {
            state.strokeSize = size
        } label: {
            ZStack {
                Circle()
                    .fill(selected ? Color.accentColor : Color.white.opacity(0.55))
                    .frame(width: diameter, height: diameter)
            }
            .frame(width: 20, height: 20)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(selected ? Color.white.opacity(0.18) : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            state.hoveredDescription = hovering ? tip : nil
        }
    }

    private var barDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.2))
            .frame(width: 1, height: 22)
            .padding(.horizontal, 2)
    }

    private var toolbarBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(nsColor: NSColor(calibratedWhite: 0.11, alpha: 0.94)))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
            )
            .shadow(color: .black.opacity(0.38), radius: 10, x: 0, y: 4)
    }
}

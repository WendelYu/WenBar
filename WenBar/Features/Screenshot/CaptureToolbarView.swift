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

    init(applyRoundedShadow: Bool) {
        self.applyRoundedShadow = applyRoundedShadow
    }
}

struct CaptureToolbarActions {
    let onToolChanged: (AnnotationTool) -> Void
    let onDeleteSelected: () -> Void
    let onUndo: () -> Void
    let onRedo: () -> Void
    let onOCR: () -> Void
    let onPin: () -> Void
    let onSave: () -> Void
    let onCopy: () -> Void
    let onCancel: () -> Void
}

struct CaptureToolbarView: View {
    @Bindable var state: CaptureToolbarState
    let actions: CaptureToolbarActions

    private static let drawingTools: [(tool: AnnotationTool, icon: String, tip: String)] = [
        (.rectangle, "rectangle", "矩形标注"),
        (.ellipse, "circle", "椭圆标注"),
        (.arrow, "arrow.up.right", "箭头标注"),
        (.line, "line.diagonal", "直线标注"),
        (.pen, "pencil.tip", "画笔自由绘制"),
        (.highlighter, "highlighter", "荧光笔高亮"),
        (.mosaic, "checkerboard.rectangle", "马赛克打码"),
        (.text, "textformat", "文字标注"),
        (.stepNumber, "1.circle", "序号标注（1, 2, 3…）")
    ]

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            primaryBar
            if state.activeTool.isDrawingTool {
                secondaryOptionsBar
            }
        }
        .fixedSize()
    }

    private var primaryBar: some View {
        HStack(spacing: 3) {
            toolButton(
                icon: "cursorarrow",
                tooltip: "选择 / 拖动或双击编辑标注 (V)",
                isSelected: state.activeTool == .select
            ) {
                state.activeTool = .select
                actions.onToolChanged(.select)
            }

            ForEach(Self.drawingTools, id: \.tool) { entry in
                toolButton(
                    icon: entry.icon,
                    tooltip: entry.tip,
                    isSelected: state.activeTool == entry.tool
                ) {
                    let next: AnnotationTool = (state.activeTool == entry.tool) ? .select : entry.tool
                    state.activeTool = next
                    actions.onToolChanged(next)
                }
            }

            barDivider

            if state.hasSelectedAnnotation {
                toolButton(
                    icon: "trash",
                    tooltip: "删除所选标注 (Delete)",
                    accentColor: .red
                ) {
                    actions.onDeleteSelected()
                }
            }

            toolButton(
                icon: "arrow.uturn.backward",
                tooltip: "撤销 (⌘Z)",
                isDisabled: !state.canUndo
            ) {
                actions.onUndo()
            }

            toolButton(
                icon: "arrow.uturn.forward",
                tooltip: "重做 (⇧⌘Z)",
                isDisabled: !state.canRedo
            ) {
                actions.onRedo()
            }

            barDivider

            toolButton(
                icon: "sparkles.rectangle.stack",
                tooltip: state.applyRoundedShadow ? "已开启圆角阴影美化（点击关闭）" : "圆角阴影美化（带壳效果）",
                isSelected: state.applyRoundedShadow,
                accentColor: .purple
            ) {
                state.applyRoundedShadow.toggle()
            }

            toolButton(
                icon: "text.viewfinder",
                tooltip: "OCR 识别选区文字 (O)",
                accentColor: .cyan
            ) {
                actions.onOCR()
            }

            toolButton(
                icon: "pin.fill",
                tooltip: "贴图到桌面置顶 (T / ⌘P)",
                accentColor: .orange
            ) {
                actions.onPin()
            }

            toolButton(
                icon: "square.and.arrow.down",
                tooltip: "保存到文件 (⌘S)"
            ) {
                actions.onSave()
            }

            barDivider

            Button {
                actions.onCancel()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("取消截图 (Esc)")

            Button {
                actions.onCopy()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .bold))
                    Text("复制")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(Color.green.gradient, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .help("复制到剪贴板并完成 (Return / 双击)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(toolbarBackground)
    }

    private var secondaryOptionsBar: some View {
        HStack(spacing: 8) {
            // Stroke / Font / Mosaic size
            HStack(spacing: 6) {
                sizeDot(size: .small, diameter: 6, tip: "小号")
                sizeDot(size: .medium, diameter: 9, tip: "中号")
                sizeDot(size: .large, diameter: 12, tip: "大号")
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
                        .help(preset.name)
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
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(state.fillShape ? Color.accentColor.opacity(0.45) : Color.white.opacity(0.1))
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(toolbarBackground)
    }

    private func toolButton(
        icon: String,
        tooltip: String,
        isSelected: Bool = false,
        isDisabled: Bool = false,
        accentColor: Color = .accentColor,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(
                    isDisabled
                        ? Color.white.opacity(0.28)
                        : (isSelected ? Color.white : Color.white.opacity(0.9))
                )
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isSelected ? accentColor : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .help(tooltip)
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
        .help(tip)
    }

    private var barDivider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.2))
            .frame(width: 1, height: 16)
            .padding(.horizontal, 3)
    }

    private var toolbarBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color(nsColor: NSColor(calibratedWhite: 0.12, alpha: 0.92)))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.75)
            )
            .shadow(color: .black.opacity(0.36), radius: 10, x: 0, y: 4)
    }
}

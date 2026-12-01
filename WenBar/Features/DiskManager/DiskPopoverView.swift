import SwiftUI
import WenBarCore

struct DiskPopoverView: View {
    @Bindable var diskManager: ExternalDriveManager
    @Bindable var settingsStore: SettingsStore
    @State private var confirmForceVolume: VolumeDescriptor?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("外接硬盘 / U盘", systemImage: "externaldrive.connected.to.line.below")
                    .font(.headline)
                Spacer()
                Button {
                    diskManager.refreshVolumes()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("刷新外接卷列表")

                if diskManager.externalVolumes.count > 1 {
                    Button("全部清理并推出") {
                        diskManager.cleanAndEjectAll()
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .disabled(diskManager.isProcessing)
                }
            }

            if let progress = diskManager.activeProgress {
                DiskProgressBanner(
                    progress: progress,
                    onSkipCleanup: { diskManager.skipCurrentCleanupAndEject() },
                    onCancel: { diskManager.cancelCurrentOperation() }
                )
            }

            if diskManager.externalVolumes.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "externaldrive.badge.checkmark")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("当前未检测到外接硬盘或 U 盘")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(diskManager.externalVolumes) { volume in
                            DiskVolumeCardView(
                                volume: volume,
                                diskManager: diskManager,
                                defaultMode: settingsStore.settings.diskCleanupMode
                            )
                        }
                    }
                }
                .frame(maxHeight: 260)
            }

            if let msg = diskManager.statusMessage {
                Text(msg)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Divider()

            // Quick anti-pollution toggles
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Toggle("禁止向 U盘/外接卷写入 .DS_Store", isOn: Binding(
                        get: { diskManager.dontWriteUSBStores },
                        set: { diskManager.setDontWriteUSBStores($0) }
                    ))
                    .toggleStyle(WenBarSwitchToggleStyle())
                    .font(.caption)

                    Spacer()

                    Button("重启 Finder 生效") {
                        diskManager.restartFinder()
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }
            }
        }
        .sheet(item: $diskManager.busyAlert) { alertState in
            BusyVolumeSheet(
                alertState: alertState,
                canDisableSpotlight: !alertState.volume.isReadOnly
                    && !alertState.volume.isTimeMachine
                    && !diskManager.hasMetadataNeverIndex(for: alertState.volume),
                onDisableSpotlight: {
                    diskManager.toggleMetadataNeverIndex(for: alertState.volume)
                },
                onRetry: {
                    let vol = alertState.volume
                    diskManager.busyAlert = nil
                    diskManager.ejectOnly(volume: vol)
                },
                onRequestForce: {
                    confirmForceVolume = alertState.volume
                },
                onDismiss: {
                    diskManager.busyAlert = nil
                }
            )
            .alert(
                "确认强制推出「\(confirmForceVolume?.name ?? "")」？",
                isPresented: Binding(
                    get: { confirmForceVolume != nil },
                    set: { if !$0 { confirmForceVolume = nil } }
                )
            ) {
                Button("取消", role: .cancel) { confirmForceVolume = nil }
                Button("强制推出", role: .destructive) {
                    if let vol = confirmForceVolume {
                        confirmForceVolume = nil
                        diskManager.forceEject(volume: vol)
                    }
                }
            } message: {
                Text("强制推出可能导致正在写入的数据丢失，请确认没有文件正在传输。")
            }
        }
    }
}

private struct DiskProgressBanner: View {
    let progress: EjectOperationProgress
    let onSkipCleanup: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)

                VStack(alignment: .leading, spacing: 1) {
                    Text(titleText)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Text(detailText)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()
            }

            if progress.phase == .cleaning {
                HStack(spacing: 6) {
                    Spacer()
                    Button("取消") {
                        onCancel()
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)

                    Button("跳过清理并推出") {
                        onSkipCleanup()
                    }
                    .controlSize(.mini)
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(8)
        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
    }

    private var titleText: String {
        switch progress.phase {
        case .cleaning:
            let prefix = progress.mode == .smartFast ? "正在智能清理" : "正在深度清理"
            return "\(prefix)「\(progress.volumeName)」…"
        case .ejecting:
            return "正在推出「\(progress.volumeName)」…"
        case .checkingBusyProcesses:
            return "正在检测占用「\(progress.volumeName)」的进程…"
        }
    }

    private var detailText: String {
        switch progress.phase {
        case .cleaning:
            return "已扫描 \(progress.scannedDirectories) 个目录 · 已清理 \(progress.removedCount) 项"
        case .ejecting:
            return "等待系统将缓存同步落盘并安全卸载（文件多时可能需要数秒）"
        case .checkingBusyProcesses:
            return "快速查询内核文件句柄占用情况…"
        }
    }
}

struct DiskVolumeCardView: View {
    let volume: VolumeDescriptor
    @Bindable var diskManager: ExternalDriveManager
    let defaultMode: DiskCleanupMode

    var body: some View {
        let activity = diskManager.activitySummary(for: volume)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: volume.isTimeMachine ? "clock.arrow.circlepath" : "externaldrive.fill")
                    .foregroundStyle(volume.isTimeMachine ? Color.green : Color.accentColor)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(volume.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)

                        Text(volume.fileSystemType)
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())

                        if volume.isTimeMachine {
                            Text("Time Machine 保护")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.green, in: Capsule())
                        } else if volume.isReadOnly {
                            Text("只读")
                                .font(.system(size: 10))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.orange.opacity(0.2), in: Capsule())
                        } else if activity.isTracking {
                            Text(activity.dirtyDirectoryCount > 0 ? "变动 \(activity.dirtyDirectoryCount) 处" : "智能追踪")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(.quaternary.opacity(0.8), in: Capsule())
                                .help("通过 FSEvents 实时追踪本次挂载期间的变动目录，推出时实现毫秒级增量清理")
                        }
                    }

                    Text("\(formatBytes(volume.availableBytes)) 可用 / 共 \(formatBytes(volume.totalBytes))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }

            ProgressView(value: volume.usedFraction)
                .progressViewStyle(.linear)

            HStack(spacing: 6) {
                if !volume.isTimeMachine && !volume.isReadOnly {
                    Button {
                        diskManager.toggleMetadataNeverIndex(for: volume)
                    } label: {
                        let active = diskManager.hasMetadataNeverIndex(for: volume)
                        Label(active ? "已禁 Spotlight" : "禁止索引", systemImage: active ? "eye.slash.fill" : "eye.slash")
                            .font(.caption2)
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                }

                Spacer()

                Button("仅推出") {
                    diskManager.ejectOnly(volume: volume)
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .disabled(diskManager.isProcessing)

                if !volume.isTimeMachine && !volume.isReadOnly {
                    Button(defaultMode == .smartFast ? "快速清理推出" : "深度清理推出") {
                        diskManager.cleanAndEject(volume: volume)
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .disabled(diskManager.isProcessing)

                    Menu {
                        Button("智能快速清理并推出") {
                            diskManager.cleanAndEject(volume: volume, modeOverride: .smartFast)
                        }
                        Button("深度全盘清理并推出") {
                            diskManager.deepCleanAndEject(volume: volume)
                        }
                        Divider()
                        Button("仅安全推出（不清理）") {
                            diskManager.ejectOnly(volume: volume)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .disabled(diskManager.isProcessing)
                    .help("选择清理与推出模式")
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }

    private func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

private struct BusyVolumeSheet: View {
    let alertState: BusyVolumeAlertState
    let canDisableSpotlight: Bool
    let onDisableSpotlight: () -> Void
    let onRetry: () -> Void
    let onRequestForce: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("无法推出「\(alertState.volume.name)」", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.orange)

            Text(alertState.errorMessage)
                .font(.caption)
                .foregroundStyle(.secondary)

            if alertState.processes.isEmpty {
                Text("未检测到明确的 lsof 文件句柄占用（可能是 Finder 窗口、Spotlight 后台索引或系统缓存回写正在使用）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("检测到以下进程正在占用此卷：")
                    .font(.caption.weight(.semibold))

                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(alertState.processes) { proc in
                            HStack {
                                Text(proc.command)
                                    .font(.caption.weight(.medium))
                                Spacer()
                                Text("PID \(proc.pid) (\(proc.user))")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                .frame(maxHeight: 120)
                .padding(8)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            }

            if canDisableSpotlight {
                HStack {
                    Text("大 U 盘常被 Spotlight (mds) 扫描占用")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("禁止索引此盘") {
                        onDisableSpotlight()
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }
            }

            HStack {
                Button("取消") { onDismiss() }
                Spacer()
                Button("强制推出", role: .destructive) { onRequestForce() }
                Button("重试推出") { onRetry() }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 360)
    }
}

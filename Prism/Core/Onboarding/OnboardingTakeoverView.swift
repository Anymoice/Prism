import SwiftUI

/// Guided Onboarding & Default File-Handler Takeover View crafted with macOS 26 Liquid Glass.
public struct OnboardingTakeoverView: View {
    @State private var selectedCategories: Set<FileAssociationManager.Category> = Set(FileAssociationManager.Category.allCases)
    private let manager = FileAssociationManager.shared
    private let permissions = PermissionsCenter.shared
    private let settings = PrismSettings.shared

    public var onFinish: (() -> Void)?

    public init(onFinish: (() -> Void)? = nil) {
        self.onFinish = onFinish
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                headerSection

                VStack(alignment: .leading, spacing: 12) {
                    Text("1. 默认文件打开方式引导接管")
                        .font(.headline)

                    ForEach(manager.statuses) { status in
                        HStack(spacing: 14) {
                            Toggle("", isOn: binding(for: status.category))
                                .labelsHidden()

                            Image(systemName: status.category.symbolName)
                                .font(.title2)
                                .foregroundStyle(.tint)
                                .frame(width: 34)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(status.category.title)
                                        .font(.subheadline.weight(.semibold))
                                    if status.isOwnedByPrism {
                                        Text("已由 Prism 接管")
                                            .font(.caption2.weight(.semibold))
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .foregroundStyle(.green)
                                            .prismClearGlassCapsule(tint: .green)
                                    } else {
                                        Text("当前：\(status.currentHandlerName)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Text(status.category.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Button("单独接管") {
                                Task {
                                    await manager.takeOver(categories: [status.category])
                                }
                            }
                            .buttonStyle(.glass)
                            .disabled(manager.isApplying)
                        }
                        .padding(14)
                        .prismGlassCard(cornerRadius: 14)
                    }

                    HStack {
                        Button {
                            Task {
                                await manager.takeOver(categories: selectedCategories)
                            }
                        } label: {
                            Label(
                                manager.isApplying ? "正在请求系统接管..." : "一键接管所选文件类型",
                                systemImage: "checkmark.seal.fill"
                            )
                        }
                        .buttonStyle(.glassProminent)
                        .disabled(selectedCategories.isEmpty || manager.isApplying)

                        Button("刷新状态") {
                            manager.refreshStatuses()
                            permissions.refreshStatuses()
                        }
                        .buttonStyle(.glass)

                        if let msg = manager.lastMessage {
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Divider()

                permissionsSection

                if let onFinish {
                    HStack {
                        Spacer()
                        Button("完成引导，进入 Prism") {
                            settings.hasCompletedOnboarding = true
                            onFinish()
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.large)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(24)
        }
        .frame(minWidth: 640, minHeight: 520)
        .onAppear {
            manager.refreshStatuses()
            permissions.refreshStatuses()
        }
        .task {
            await permissions.probeScreenCaptureLive()
        }
    }

    private var headerSection: some View {
        HStack(spacing: 16) {
            Image(systemName: "prism.fill")
                .symbolRenderingMode(.hierarchical)
                .font(.system(size: 42, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 64, height: 64)
                .prismGlassCard(cornerRadius: 18)

            VStack(alignment: .leading, spacing: 4) {
                Text("欢迎使用 Prism（棱镜）")
                    .font(.title2.bold())
                Text("纯 macOS 26+/27 原生 Liquid Glass 八合一效率套件 — 截图贴图翻译、高清录屏、加密剪贴板、解压缩、HDR 看图、鼠标滚轮增强、PDF 工具箱与护眼番茄钟。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var permissionsSection: some View {
        let columns = [
            GridItem(.flexible(), spacing: 10),
            GridItem(.flexible(), spacing: 10)
        ]

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("2. 按需系统权限状态（任一权限未开启仅停用对应模块，不影响其余功能）")
                    .font(.headline)
                Spacer()
                Button("重启 Prism 生效") {
                    permissions.relaunchSelf()
                }
                .buttonStyle(.glass)
                .controlSize(.small)

                Button("已授权仍弹窗？重置缓存并重启") {
                    permissions.resetStaleTCCAndRelaunch()
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }

            GlassEffectContainer(spacing: 10) {
                LazyVGrid(columns: columns, spacing: 10) {
                    permissionCard(
                        icon: "rectangle.dashed.badge.record",
                        title: "屏幕与系统音频录制",
                        subtitle: "区域/多屏截图、长截图、窗口与内录声音",
                        granted: permissions.hasScreenCapture,
                        actionTitle: "授权"
                    ) {
                        permissions.requestScreenCaptureExplicitly()
                    }

                    permissionCard(
                        icon: "hand.point.up.left.fill",
                        title: "辅助功能",
                        subtitle: "外接鼠标滚轮反转平滑、剪贴板回车自动粘贴",
                        granted: permissions.hasAccessibility,
                        actionTitle: "授权"
                    ) {
                        if !permissions.requestAccessibilityIfNeeded(prompt: true) {
                            permissions.openSystemSettingsPane("Privacy_Accessibility")
                        }
                    }

                    permissionCard(
                        icon: "keyboard",
                        title: "输入监控",
                        subtitle: "录屏时实时显示快捷键按键回显胶囊",
                        granted: permissions.hasInputMonitoring,
                        actionTitle: "授权"
                    ) {
                        if !permissions.requestInputMonitoringIfNeeded(prompt: true) {
                            permissions.openSystemSettingsPane("Privacy_ListenEvent")
                        }
                    }

                    permissionCard(
                        icon: "mic.fill",
                        title: "麦克风",
                        subtitle: "录屏讲解配音与实时音量电平表",
                        granted: permissions.hasMicrophone,
                        actionTitle: "授权"
                    ) {
                        Task { _ = await permissions.requestMicrophoneIfNeeded() }
                    }

                    permissionCard(
                        icon: "video.fill",
                        title: "摄像头",
                        subtitle: "录屏人像画中画 (PiP) 悬浮窗",
                        granted: permissions.hasCamera,
                        actionTitle: "授权"
                    ) {
                        Task { _ = await permissions.requestCameraIfNeeded() }
                    }

                    permissionCard(
                        icon: "bell.badge.fill",
                        title: "系统通知",
                        subtitle: "护眼休息、番茄钟完成与应用每日限额提醒",
                        granted: permissions.hasNotifications,
                        actionTitle: "授权"
                    ) {
                        Task { _ = await permissions.requestNotificationsExplicitly() }
                    }
                }
            }

            HStack(spacing: 12) {
                Image(systemName: "doc.on.clipboard.fill")
                    .font(.title3)
                    .foregroundStyle(.cyan)
                VStack(alignment: .leading, spacing: 2) {
                    Text("7. 剪贴板访问免弹窗引导（从其他 App 粘贴）")
                        .font(.caption.weight(.semibold))
                    Text("在「系统设置 → 隐私与安全性 → 从其他 App 粘贴」中将 Prism 设为「始终允许」，即可无感静默记录剪贴板。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("跳转系统设置") {
                    permissions.openPasteboardSettings()
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
            .padding(12)
            .prismGlassCard(cornerRadius: 12)
        }
    }

    private func permissionCard(
        icon: String,
        title: String,
        subtitle: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 10) {
            Image(systemName: granted ? "checkmark.circle.fill" : icon)
                .font(.title3)
                .foregroundStyle(granted ? .green : .orange)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if granted {
                Text("已授权")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.green)
            } else {
                Button(actionTitle, action: action)
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .prismGlassCard(cornerRadius: 12)
    }

    private func binding(for category: FileAssociationManager.Category) -> Binding<Bool> {
        Binding(
            get: { selectedCategories.contains(category) },
            set: { isOn in
                if isOn {
                    selectedCategories.insert(category)
                } else {
                    selectedCategories.remove(category)
                }
            }
        )
    }
}

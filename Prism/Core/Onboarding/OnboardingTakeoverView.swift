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
                Text("纯 macOS 26+ 原生 Liquid Glass 效率工具套件 — 截图贴图、录屏、剪贴板、解压缩、HDR 看图、PDF 工具箱与护眼休息。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var permissionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("2. 按需系统权限状态（自用非沙盒全功能模式）")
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

            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 12) {
                    permissionPill(
                        title: "屏幕录制与内录",
                        granted: permissions.hasScreenCapture,
                        actionTitle: "授权"
                    ) {
                        permissions.requestScreenCaptureExplicitly()
                    }

                    permissionPill(
                        title: "辅助功能（自动粘贴）",
                        granted: permissions.hasAccessibility,
                        actionTitle: "授权"
                    ) {
                        _ = permissions.requestAccessibilityIfNeeded(prompt: true)
                    }

                    permissionPill(
                        title: "输入监控（录屏按键回显）",
                        granted: permissions.hasInputMonitoring,
                        actionTitle: "授权"
                    ) {
                        if !permissions.requestInputMonitoringIfNeeded(prompt: true) {
                            permissions.openSystemSettingsPane("Privacy_ListenEvent")
                        }
                    }
                }
            }
        }
    }

    private func permissionPill(
        title: String,
        granted: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(granted ? .green : .orange)
            Text(title)
                .font(.caption.weight(.medium))
            if !granted {
                Button(actionTitle, action: action)
                    .buttonStyle(.glass)
                    .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .prismClearGlassCapsule(tint: granted ? .green : nil)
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

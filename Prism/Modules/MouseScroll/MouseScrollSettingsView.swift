import AppKit
import SwiftUI

/// Native SwiftUI Settings & Live Control Panel for Prism Module 8: Mouse Wheel Enhancer.
public struct MouseScrollSettingsView: View {
    @Bindable private var settings = PrismSettings.shared
    private let engine = MouseScrollEngine.shared
    private let permissions = PermissionsCenter.shared

    @State private var newExcludeBundleID: String = ""

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerCard

                directionAndSmoothCard

                perAppExclusionCard
            }
            .padding(24)
        }
        .onChange(of: settings.mouseScrollReverseVertical) { _, _ in engine.pushConfigSnapshot() }
        .onChange(of: settings.mouseScrollReverseHorizontal) { _, _ in engine.pushConfigSnapshot() }
        .onChange(of: settings.mouseScrollSmoothEnabled) { _, _ in engine.pushConfigSnapshot() }
        .onChange(of: settings.mouseScrollStepSize) { _, _ in engine.pushConfigSnapshot() }
        .onChange(of: settings.mouseScrollSpeed) { _, _ in engine.pushConfigSnapshot() }
        .onChange(of: settings.mouseScrollInertiaDuration) { _, _ in engine.pushConfigSnapshot() }
        .onChange(of: settings.mouseScrollExcludedBundleIDs) { _, _ in engine.pushConfigSnapshot() }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "computermouse.fill")
                    .font(.title2)
                    .foregroundStyle(.blue)

                VStack(alignment: .leading, spacing: 2) {
                    Text("鼠标滚轮增强（独立原生 CGEventTap 引擎）")
                        .font(.headline)
                    Text(engine.lastStatusMessage)
                        .font(.caption)
                        .foregroundStyle(engine.isTapActive ? .green : .secondary)
                }

                Spacer()

                Toggle("启用鼠标滚轮增强", isOn: $settings.isMouseScrollEnabled)
                    .toggleStyle(.switch)
            }

            if settings.isMouseScrollEnabled && !permissions.hasAccessibility {
                HStack(spacing: 10) {
                    Label("需要「辅助功能」权限才能拦截并平滑改写外接鼠标滚轮事件。", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("前往授权") {
                        permissions.requestAccessibilityIfNeeded(prompt: true)
                        permissions.openSystemSettingsPane("Privacy_Accessibility")
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.small)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10).fill(.orange.opacity(0.12)))
            }

            if engine.isTapActive {
                HStack(spacing: 12) {
                    Button(engine.isTemporarilyPaused ? "恢复滚轮增强" : "一键临时暂停") {
                        engine.isTemporarilyPaused.toggle()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)

                    Text("仅作用于外接鼠标离散滚轮，自动放行触控板与妙控鼠标手势，超时自动恢复监听。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(18)
        .prismGlassCard(cornerRadius: 18)
    }

    private var directionAndSmoothCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("方向反转与平滑滚动曲线")
                .font(.headline)

            HStack(spacing: 24) {
                Toggle("反转垂直滚轮方向（不影响触控板）", isOn: $settings.mouseScrollReverseVertical)
                Toggle("反转水平滚轮方向", isOn: $settings.mouseScrollReverseHorizontal)
            }
            .font(.subheadline)

            Divider().opacity(0.3)

            Toggle("开启 120Hz 平滑滚动插值（消除步进卡顿感）", isOn: $settings.mouseScrollSmoothEnabled)
                .font(.subheadline.weight(.medium))

            if settings.mouseScrollSmoothEnabled {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("单格步长：\(Int(settings.mouseScrollStepSize)) px")
                            .frame(width: 150, alignment: .leading)
                        Slider(value: $settings.mouseScrollStepSize, in: 16...80, step: 2)
                    }
                    HStack {
                        Text("滚动倍速：\(String(format: "%.2fx", settings.mouseScrollSpeed))")
                            .frame(width: 150, alignment: .leading)
                        Slider(value: $settings.mouseScrollSpeed, in: 0.5...2.5, step: 0.05)
                    }
                    HStack {
                        Text("惯性时长：\(Int(settings.mouseScrollInertiaDuration * 1000)) ms")
                            .frame(width: 150, alignment: .leading)
                        Slider(value: $settings.mouseScrollInertiaDuration, in: 0.10...0.60, step: 0.02)
                    }
                }
                .font(.caption.monospacedDigit())
            }
        }
        .padding(18)
        .prismGlassCard(cornerRadius: 18)
    }

    private var perAppExclusionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("应用排除列表（在这些应用内保持系统原生滚轮）")
                    .font(.headline)
                Spacer()
                Button("选择应用添加...") {
                    pickAppToExclude()
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }

            HStack(spacing: 8) {
                TextField("或手动输入 Bundle ID（如 com.apple.Terminal）", text: $newExcludeBundleID)
                    .textFieldStyle(.roundedBorder)
                Button("添加") {
                    let trimmed = newExcludeBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, !settings.mouseScrollExcludedBundleIDs.contains(trimmed) else { return }
                    settings.mouseScrollExcludedBundleIDs.append(trimmed)
                    newExcludeBundleID = ""
                }
                .buttonStyle(.glass)
            }

            if settings.mouseScrollExcludedBundleIDs.isEmpty {
                Text("暂无排除应用，所有应用均生效。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(settings.mouseScrollExcludedBundleIDs, id: \.self) { bid in
                    HStack {
                        Text(bid)
                            .font(.system(size: 12.5, design: .monospaced))
                        Spacer()
                        Button {
                            settings.mouseScrollExcludedBundleIDs.removeAll { $0 == bid }
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.05)))
                }
            }
        }
        .padding(18)
        .prismGlassCard(cornerRadius: 18)
    }

    private func pickAppToExclude() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK,
              let url = panel.url,
              let bundle = Bundle(url: url),
              let bid = bundle.bundleIdentifier else { return }
        if !settings.mouseScrollExcludedBundleIDs.contains(bid) {
            settings.mouseScrollExcludedBundleIDs.append(bid)
        }
    }
}

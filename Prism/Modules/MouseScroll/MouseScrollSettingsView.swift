import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Native SwiftUI Settings & Live Control Panel for Prism Module 8: Mouse Wheel & Side-Button Enhancer.
public struct MouseScrollSettingsView: View {
    @Bindable private var settings = PrismSettings.shared
    private let engine = MouseScrollEngine.shared
    private let permissions = PermissionsCenter.shared

    @State private var manualBundleID: String = ""

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerCard

                directionSmoothAndModifiersCard

                hidDeviceProfilesCard

                perAppProfilesCard
            }
            .padding(24)
        }
        .onChange(of: settings.mouseScrollReverseVertical) { _, _ in engine.pushConfigSnapshot() }
        .onChange(of: settings.mouseScrollReverseHorizontal) { _, _ in engine.pushConfigSnapshot() }
        .onChange(of: settings.mouseScrollSmoothEnabled) { _, _ in engine.pushConfigSnapshot() }
        .onChange(of: settings.mouseScrollStepSize) { _, _ in engine.pushConfigSnapshot() }
        .onChange(of: settings.mouseScrollSpeed) { _, _ in engine.pushConfigSnapshot() }
        .onChange(of: settings.mouseScrollInertiaDuration) { _, _ in engine.pushConfigSnapshot() }
        .onChange(of: settings.mouseScrollShiftHorizontalEnabled) { _, _ in engine.pushConfigSnapshot() }
        .onChange(of: settings.mouseScrollOptionFlywheelEnabled) { _, _ in engine.pushConfigSnapshot() }
        .onChange(of: settings.mouseMiddleClickDragScrollEnabled) { _, _ in engine.pushConfigSnapshot() }
        .onChange(of: settings.mouseScrollSideButtonMode) { _, _ in engine.pushConfigSnapshot() }
        .onChange(of: settings.mouseScrollExcludedBundleIDs) { _, _ in engine.pushConfigSnapshot() }
        .onChange(of: settings.mouseScrollAppProfiles) { _, _ in engine.pushConfigSnapshot() }
        .onChange(of: settings.mouseDeviceProfiles) { _, _ in engine.pushConfigSnapshot() }
        .onAppear {
            engine.refreshConnectedHIDMice()
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "computermouse.fill")
                    .font(.title2)
                    .foregroundStyle(.blue)

                VStack(alignment: .leading, spacing: 2) {
                    Text("鼠标滚轮与侧键增强（ProMotion VSync 平滑 + IOHID 物理设备识别）")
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
                    Label("需要「辅助功能」权限才能拦截并平滑改写外接鼠标滚轮与侧键事件。", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("前往授权") {
                        _ = permissions.requestAccessibilityIfNeeded(prompt: true)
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

                    Text("仅作用于外接鼠标离散滚轮，100% 放行触控板与妙控鼠标原生多指手势 · CADisplayLink 自适应 60Hz–144Hz 屏幕刷新率。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(18)
        .prismGlassCard(cornerRadius: 18)
    }

    private var directionSmoothAndModifiersCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("方向反转、VSync 平滑曲线、中键拖拽滚动与侧键映射")
                .font(.headline)

            HStack(spacing: 24) {
                Toggle("反转垂直滚轮方向（不影响触控板）", isOn: $settings.mouseScrollReverseVertical)
                Toggle("反转水平滚轮方向", isOn: $settings.mouseScrollReverseHorizontal)
            }
            .font(.subheadline)

            HStack(spacing: 24) {
                Toggle("按住 Shift + 垂直滚轮 → 转为水平滚动", isOn: $settings.mouseScrollShiftHorizontalEnabled)
                Toggle("按住 Option (⌥) + 滚轮 → 3x 飞轮高速滚动", isOn: $settings.mouseScrollOptionFlywheelEnabled)
            }
            .font(.subheadline)

            Toggle("按住鼠标中键 (滚轮按下拖拽) → 全向平滑画布滚动（不影响单击中键打开新标签页）", isOn: $settings.mouseMiddleClickDragScrollEnabled)
                .font(.subheadline)

            HStack(spacing: 12) {
                Text("外接鼠标侧键 (Button 4 / 5) 功能映射：")
                    .font(.subheadline)
                Picker("", selection: $settings.mouseScrollSideButtonMode) {
                    ForEach(PrismSettings.MouseSideButtonMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(width: 250)
            }

            Divider().opacity(0.3)

            Toggle("开启 CADisplayLink ProMotion VSync 指数衰减平滑滚动插值", isOn: $settings.mouseScrollSmoothEnabled)
                .font(.subheadline.weight(.medium))

            if settings.mouseScrollSmoothEnabled {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("单格步长：\(Int(settings.mouseScrollStepSize)) px")
                            .frame(width: 150, alignment: .leading)
                        Slider(value: $settings.mouseScrollStepSize, in: 16...80, step: 2)
                    }
                    HStack {
                        Text("全局倍速：\(String(format: "%.2fx", settings.mouseScrollSpeed))")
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

    private var hidDeviceProfilesCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("外接物理鼠标独立参数 (IOHIDManager 硬件识别)")
                    .font(.headline)
                Spacer()
                Button("重新扫描鼠标") {
                    engine.refreshConnectedHIDMice()
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }

            if engine.connectedHIDMice.isEmpty {
                Text("当前未检测到外接 USB / 蓝牙鼠标（内置触控板已自动排除）。接入罗技、雷蛇等鼠标后点击「重新扫描鼠标」即可按设备设置专属反转与倍速。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 8) {
                    ForEach(engine.connectedHIDMice) { dev in
                        let alreadyAdded = settings.mouseDeviceProfiles.contains(where: { $0.deviceKey == dev.deviceKey })
                        Button {
                            guard !alreadyAdded else { return }
                            settings.mouseDeviceProfiles.append(
                                PrismSettings.MouseHIDDeviceProfile(
                                    deviceKey: dev.deviceKey,
                                    productName: dev.productName,
                                    reverseVertical: settings.mouseScrollReverseVertical,
                                    speedMultiplier: 1.0
                                )
                            )
                        } label: {
                            Label(
                                "\(dev.productName) [\(dev.transport)] \(alreadyAdded ? "✓" : "+")",
                                systemImage: "computermouse"
                            )
                            .font(.caption)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .disabled(alreadyAdded)
                    }
                }
            }

            ForEach($settings.mouseDeviceProfiles) { $devProfile in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(devProfile.productName)
                            .font(.subheadline.weight(.semibold))
                        Text("HID \(devProfile.deviceKey)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    .frame(width: 190, alignment: .leading)

                    Toggle("反转滚轮", isOn: $devProfile.reverseVertical)
                        .font(.caption)

                    HStack(spacing: 6) {
                        Text(String(format: "%.1fx", devProfile.speedMultiplier))
                            .font(.caption.monospacedDigit())
                            .frame(width: 36)
                        Slider(value: $devProfile.speedMultiplier, in: 0.4...3.0, step: 0.1)
                            .frame(width: 110)
                    }

                    Spacer()

                    Button {
                        let key = devProfile.deviceKey
                        settings.mouseDeviceProfiles.removeAll { $0.deviceKey == key }
                    } label: {
                        Image(systemName: "trash").foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.05)))
            }
        }
        .padding(18)
        .prismGlassCard(cornerRadius: 18)
    }

    private var perAppProfilesCard: some View {
        let runningApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != nil
        }

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("按应用独立调速、平滑覆盖或排除")
                    .font(.headline)
                Spacer()

                Menu("从正在运行的应用添加") {
                    ForEach(runningApps, id: \.processIdentifier) { app in
                        if let bid = app.bundleIdentifier {
                            Button("\(app.localizedName ?? bid) (\(bid))") {
                                upsertProfile(bundleID: bid, appName: app.localizedName ?? bid)
                            }
                        }
                    }
                }
                .controlSize(.small)

                Button("从访达选择应用...") {
                    pickAppFromDisk()
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }

            HStack(spacing: 8) {
                TextField("或输入应用 Bundle ID（如 com.apple.Terminal）", text: $manualBundleID)
                    .textFieldStyle(.roundedBorder)
                Button("添加配置") {
                    let trimmed = manualBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    upsertProfile(bundleID: trimmed, appName: trimmed)
                    manualBundleID = ""
                }
                .buttonStyle(.glass)
            }

            if settings.mouseScrollAppProfiles.isEmpty && settings.mouseScrollExcludedBundleIDs.isEmpty {
                Text("暂无单应用特殊配置，当前所有应用均按全局平滑曲线与倍速运行（如游戏或终端需禁用平滑，可在此单独配置）。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach($settings.mouseScrollAppProfiles) { $profile in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(profile.appName)
                                .font(.subheadline.weight(.semibold))
                            Text(profile.bundleID)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: 190, alignment: .leading)

                        Toggle("排除此应用", isOn: $profile.isExcluded)
                            .font(.caption)

                        if !profile.isExcluded {
                            HStack(spacing: 4) {
                                Text("\(String(format: "%.1fx", profile.speedMultiplier))")
                                    .font(.caption.monospacedDigit())
                                    .frame(width: 34)
                                Slider(value: $profile.speedMultiplier, in: 0.3...3.0, step: 0.1)
                                    .frame(width: 90)
                            }

                            Picker("", selection: Binding(
                                get: {
                                    if let ov = profile.smoothOverride { return ov ? 1 : 2 }
                                    return 0
                                },
                                set: { tag in
                                    if tag == 0 { profile.smoothOverride = nil }
                                    else if tag == 1 { profile.smoothOverride = true }
                                    else { profile.smoothOverride = false }
                                }
                            )) {
                                Text("平滑:跟随全局").tag(0)
                                Text("强制平滑").tag(1)
                                Text("强制原生步进").tag(2)
                            }
                            .labelsHidden()
                            .frame(width: 125)
                        }

                        Spacer()

                        Button {
                            let bid = profile.bundleID
                            settings.mouseScrollAppProfiles.removeAll { $0.bundleID == bid }
                            settings.mouseScrollExcludedBundleIDs.removeAll { $0 == bid }
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.05)))
                }

                // Legacy excluded bundle IDs if any
                ForEach(
                    settings.mouseScrollExcludedBundleIDs.filter { bid in
                        !settings.mouseScrollAppProfiles.contains(where: { $0.bundleID == bid })
                    },
                    id: \.self
                ) { bid in
                    HStack {
                        Text("\(bid)（已排除）")
                            .font(.system(size: 12, design: .monospaced))
                        Spacer()
                        Button {
                            settings.mouseScrollExcludedBundleIDs.removeAll { $0 == bid }
                        } label: {
                            Image(systemName: "trash").foregroundStyle(.red)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(0.05)))
                }
            }
        }
        .padding(18)
        .prismGlassCard(cornerRadius: 18)
    }

    private func upsertProfile(bundleID: String, appName: String) {
        guard !settings.mouseScrollAppProfiles.contains(where: { $0.bundleID == bundleID }) else { return }
        settings.mouseScrollAppProfiles.append(
            PrismSettings.MouseScrollAppProfile(
                bundleID: bundleID,
                appName: appName,
                isExcluded: false,
                speedMultiplier: 1.0,
                smoothOverride: nil
            )
        )
    }

    private func pickAppFromDisk() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK,
              let url = panel.url,
              let bundle = Bundle(url: url),
              let bid = bundle.bundleIdentifier else { return }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        upsertProfile(bundleID: bid, appName: name)
    }
}

import AppKit
import SwiftUI

/// Non-activating Liquid Glass Clipboard Quick Panel (`⌥V`) with instant search, category chips,
/// live image/color previews, Pin-to-Screen bridge, and direct auto-paste.
public struct ClipboardQuickPanelView: View {
    private let service = ClipboardService.shared

    public var onSelectPaste: ((ClipboardEntry, Bool) -> Void)?
    public var onClose: (() -> Void)?

    @State private var query: String = ""
    @State private var selectedFilter: FilterTab = .all
    @State private var selectedID: String?

    public enum FilterTab: String, CaseIterable, Identifiable {
        case all = "全部"
        case pinned = "收藏"
        case text = "文本"
        case image = "图片"
        case file = "文件"
        case link = "链接"
        case color = "色值"

        public var id: String { rawValue }
    }

    public init(
        onSelectPaste: ((ClipboardEntry, Bool) -> Void)? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.onSelectPaste = onSelectPaste
        self.onClose = onClose
    }

    private var filteredItems: [ClipboardEntry] {
        service.items.filter { item in
            let matchesTab: Bool
            switch selectedFilter {
            case .all: matchesTab = true
            case .pinned: matchesTab = item.isPinned
            case .text: matchesTab = item.kind == .text
            case .image: matchesTab = item.kind == .image
            case .file: matchesTab = item.kind == .file
            case .link: matchesTab = item.kind == .link
            case .color: matchesTab = item.kind == .color
            }
            guard matchesTab else { return false }
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return true }
            if item.previewTitle.localizedCaseInsensitiveContains(trimmed) { return true }
            if let body = item.textContent, body.localizedCaseInsensitiveContains(trimmed) { return true }
            if let app = item.sourceAppName, app.localizedCaseInsensitiveContains(trimmed) { return true }
            return false
        }
    }

    public var body: some View {
        VStack(spacing: 10) {
            searchAndFilterHeader

            if filteredItems.isEmpty {
                ContentUnavailableView(
                    "暂无匹配的剪贴板记录",
                    systemImage: "clipboard",
                    description: Text("已自动忽略密码与隐私剪贴板条目")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(filteredItems.enumerated()), id: \.element.id) { index, entry in
                            clipboardRow(entry: entry, shortcutIndex: index < 9 ? index + 1 : nil)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
                }
            }

            footerBar
        }
        .padding(.top, 12)
    }

    private var searchAndFilterHeader: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索剪贴板历史、来源应用或链接...", text: $query)
                    .textFieldStyle(.plain)
                    .font(.body)

                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }

                if let onClose {
                    Button(action: onClose) {
                        Text("Esc")
                            .font(.caption2.monospaced())
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 14)

            ScrollView(.horizontal, showsIndicators: false) {
                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(FilterTab.allCases) { tab in
                            Button(tab.rawValue) {
                                selectedFilter = tab
                            }
                            .buttonStyle(.glass)
                            .tint(selectedFilter == tab ? .accentColor : nil)
                            .controlSize(.small)
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }
        }
    }

    private func clipboardRow(entry: ClipboardEntry, shortcutIndex: Int?) -> some View {
        HStack(spacing: 12) {
            leadingBadge(for: entry)

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.previewTitle)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)

                HStack(spacing: 8) {
                    Text(entry.kind.label)
                    if let app = entry.sourceAppName {
                        Text("· \(app)")
                    }
                    Text("· \(entry.createdAt, style: .relative)")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }

            Spacer()

            if let shortcutIndex {
                Text("⌘\(shortcutIndex)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 4) {
                if entry.kind == .image, let path = entry.mediaPath {
                    Button {
                        if let img = NSImage(contentsOfFile: path) {
                            PinnedImageManager.shared.pin(image: img)
                        }
                    } label: {
                        Image(systemName: "pin.square")
                    }
                    .buttonStyle(.plain)
                    .help("将图片置顶贴在桌面")
                }

                Button {
                    service.togglePin(entry)
                } label: {
                    Image(systemName: entry.isPinned ? "pin.fill" : "pin")
                        .foregroundStyle(entry.isPinned ? .yellow : .secondary)
                }
                .buttonStyle(.plain)
                .help(entry.isPinned ? "取消收藏" : "固定收藏")

                Button {
                    onSelectPaste?(entry, true)
                } label: {
                    Image(systemName: "text.badge.checkmark")
                }
                .buttonStyle(.plain)
                .help("纯文本无格式粘贴")

                Button {
                    service.delete(entry)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("删除此条记录")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(selectedID == entry.id ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.05))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            selectedID = entry.id
            if let onSelectPaste {
                onSelectPaste(entry, false)
            } else {
                service.pasteToActiveApp(entry: entry, plainTextOnly: false)
            }
        }
    }

    @ViewBuilder
    private func leadingBadge(for entry: ClipboardEntry) -> some View {
        switch entry.kind {
        case .image:
            if let path = entry.mediaPath, let img = NSImage(contentsOfFile: path) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 40, height: 40)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else {
                iconBox(entry.kind.icon)
            }
        case .color:
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(colorFromHex(entry.textContent ?? "#888888"))
                .frame(width: 36, height: 36)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(.white.opacity(0.35), lineWidth: 1)
                )
        default:
            iconBox(entry.kind.icon)
        }
    }

    private func iconBox(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.title3)
            .foregroundStyle(.tint)
            .frame(width: 36, height: 36)
    }

    private var footerBar: some View {
        HStack {
            Toggle(
                service.isTemporarilyPaused ? "已暂停记录" : "实时记录中（自动过滤密码）",
                isOn: Binding(
                    get: { !service.isTemporarilyPaused },
                    set: { service.isTemporarilyPaused = !$0 }
                )
            )
            .font(.caption)
            .toggleStyle(.switch)
            .controlSize(.mini)

            Spacer()

            Text("共 \(service.items.count) 条")
                .font(.caption2)
                .foregroundStyle(.secondary)

            Button("清空未收藏") {
                service.clearUnpinned()
            }
            .buttonStyle(.glass)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    private func colorFromHex(_ hex: String) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }
}

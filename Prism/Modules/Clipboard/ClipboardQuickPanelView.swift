import AppKit
import SwiftUI

/// Two-pane Liquid Glass Clipboard & Snippets Center:
/// - Top search capsule (searches text, link, #HEX, source app, AND silent Vision OCR text inside copied images!)
/// - Category filter pills (`全部 / 收藏 / 文本 / 图片 / 文件 / 短语`) + Source App dropdown + Target App indicator
/// - Full AES-256-GCM decrypted image & RTF rendering + inline image OCR preview
/// - Built-in **Snippets (`短语`)** template manager supporting `{{date}}`, `{{time}}`, `{{datetime}}`, `{{clipboard}}`, `{{uuid}}`
public struct ClipboardQuickPanelView: View {
    private let service = ClipboardService.shared

    public var onSelectPaste: ((ClipboardEntry, Bool) -> Void)?
    public var onCopyOnly: ((ClipboardEntry) -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onClose: (() -> Void)?

    @State private var query: String = ""
    @State private var selectedFilter: FilterTab = .all
    @State private var selectedSourceApp: String? = nil
    @State private var selectedID: String?
    @State private var selectedSnippetID: String?
    @State private var draftSnippetTitle: String = ""
    @State private var draftSnippetKeyword: String = ""
    @State private var draftSnippetContent: String = ""
    @State private var isCreatingNewSnippet: Bool = false
    @State private var isMultiSelectMode: Bool = false
    @State private var multiSelectedIDs: [String] = []
    @State private var transformedPreviewText: String? = nil
    @State private var transformedLabel: String? = nil
    @State private var qrCodePreviewImage: NSImage? = nil
    @State private var selectedPinboardTag: String? = nil
    @FocusState private var isSearchFocused: Bool

    public enum FilterTab: String, CaseIterable, Identifiable {
        case all = "全部"
        case pinned = "收藏"
        case text = "文本"
        case image = "图片"
        case file = "文件"
        case snippets = "短语"

        public var id: String { rawValue }
    }

    public init(
        onSelectPaste: ((ClipboardEntry, Bool) -> Void)? = nil,
        onCopyOnly: ((ClipboardEntry) -> Void)? = nil,
        onOpenSettings: (() -> Void)? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.onSelectPaste = onSelectPaste
        self.onCopyOnly = onCopyOnly
        self.onOpenSettings = onOpenSettings
        self.onClose = onClose
    }

    private var filteredItems: [ClipboardEntry] {
        service.items.filter { item in
            let matchesTab: Bool
            switch selectedFilter {
            case .all: matchesTab = true
            case .pinned: matchesTab = item.isPinned
            case .text: matchesTab = (item.kind == .text || item.kind == .link || item.kind == .color)
            case .image: matchesTab = (item.kind == .image)
            case .file: matchesTab = (item.kind == .file)
            case .snippets: return false
            }
            guard matchesTab else { return false }

            if let srcFilter = selectedSourceApp, item.sourceAppName != srcFilter {
                return false
            }
            if let tagFilter = selectedPinboardTag, item.pinboardTag != tagFilter {
                return false
            }

            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return true }
            if item.previewTitle.localizedCaseInsensitiveContains(trimmed) { return true }
            if let tag = item.pinboardTag, tag.localizedCaseInsensitiveContains(trimmed) { return true }
            if let body = item.textContent ?? (item.hasDeferredPayload ? service.loadFullText(for: item) : nil),
               body.localizedCaseInsensitiveContains(trimmed) { return true }
            if let ocr = item.ocrText, ocr.localizedCaseInsensitiveContains(trimmed) { return true }
            if let app = item.sourceAppName, app.localizedCaseInsensitiveContains(trimmed) { return true }
            return false
        }
    }

    private var filteredSnippets: [ClipboardSnippet] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return service.snippets }
        return service.snippets.filter { s in
            s.title.localizedCaseInsensitiveContains(trimmed) ||
            s.keyword.localizedCaseInsensitiveContains(trimmed) ||
            s.content.localizedCaseInsensitiveContains(trimmed)
        }
    }

    private var selectedEntry: ClipboardEntry? {
        if let selectedID, let found = filteredItems.first(where: { $0.id == selectedID }) {
            return found
        }
        return filteredItems.first
    }

    private var selectedSnippet: ClipboardSnippet? {
        if let selectedSnippetID, let found = filteredSnippets.first(where: { $0.id == selectedSnippetID }) {
            return found
        }
        return filteredSnippets.first
    }

    public var body: some View {
        VStack(spacing: 0) {
            topSearchRow
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)

            filterAndTargetRow
                .padding(.horizontal, 16)
                .padding(.bottom, 12)

            Divider()
                .opacity(0.35)

            if selectedFilter == .snippets {
                snippetsSplitWorkspace
                    .padding(14)
            } else {
                HStack(spacing: 12) {
                    leftListPane
                        .frame(minWidth: 330, idealWidth: 365, maxWidth: 400)

                    rightDetailPane
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(14)
            }

            Divider()
                .opacity(0.35)

            bottomKeyboardLegendBar
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
        }
        .onAppear {
            if selectedID == nil {
                selectedID = filteredItems.first?.id
            }
            if selectedSnippetID == nil, let firstSnip = service.snippets.first {
                selectSnippetForEdit(firstSnip)
            }
            isSearchFocused = true
        }
        .onChange(of: selectedID) { _, _ in
            transformedPreviewText = nil
            transformedLabel = nil
            qrCodePreviewImage = nil
        }
        .onChange(of: filteredItems.map(\.id)) { _, ids in
            if let cur = selectedID, !ids.contains(cur) {
                selectedID = ids.first
            } else if selectedID == nil {
                selectedID = ids.first
            }
        }
        .onKeyPress(.downArrow) {
            if selectedFilter == .snippets {
                moveSnippetSelection(delta: 1)
            } else {
                moveSelection(delta: 1)
            }
            return .handled
        }
        .onKeyPress(.upArrow) {
            if selectedFilter == .snippets {
                moveSnippetSelection(delta: -1)
            } else {
                moveSelection(delta: -1)
            }
            return .handled
        }
        .onKeyPress(.return) {
            if selectedFilter == .snippets {
                guard !isCreatingNewSnippet, let snip = selectedSnippet else { return .ignored }
                onClose?()
                service.expandAndPasteSnippet(snip)
                return .handled
            }
            guard let entry = selectedEntry else { return .ignored }
            if NSEvent.modifierFlags.contains(.shift) {
                let txt = service.loadFullText(for: entry) ?? entry.ocrText ?? entry.previewTitle
                onClose?()
                service.autoTypeToActiveApp(text: txt)
                return .handled
            }
            let isOption = NSEvent.modifierFlags.contains(.option)
            triggerPaste(entry: entry, plainOnly: isOption)
            return .handled
        }
        .onKeyPress(.tab) {
            cycleFilterTab()
            return .handled
        }
        .onKeyPress(.escape) {
            onClose?()
            return .handled
        }
        .background(keyboardShortcutBridges)
    }

    // MARK: - Top Row (Search + Count + Clear + Settings)

    private var topSearchRow: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.blue)
                    .font(.system(size: 14, weight: .semibold))

                TextField("搜索文字、图片内静默 OCR 文字、链接、#HEX 色值或快捷短语...", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13.5))
                    .focused($isSearchFocused)

                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.primary.opacity(0.08))
            )

            Text(selectedFilter == .snippets ? "短语 \(service.snippets.count)" : "共 \(service.items.count) 条")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.blue)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(.primary.opacity(0.08)))

            if !service.pasteStack.isEmpty {
                Menu {
                    Button("粘贴下一条 (⌥⇧V)") {
                        onClose?()
                        service.pasteNextFromStack()
                    }
                    Divider()
                    ForEach(Array(service.pasteStack.enumerated()), id: \.offset) { idx, item in
                        Button("\(idx + 1). \(String(item.previewTitle.prefix(24)))") {
                            service.removeFromPasteStack(at: idx)
                        }
                    }
                    Divider()
                    Button("清空粘贴队列") {
                        service.clearPasteStack()
                    }
                } label: {
                    Label("队列 \(service.pasteStack.count)", systemImage: "text.line.first.and.arrowtriangle.forward")
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .menuStyle(.borderlessButton)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                .help("FIFO 粘贴队列：按顺序逐条粘贴")
            }

            if selectedFilter == .snippets {
                Button {
                    startCreatingSnippet()
                } label: {
                    Label("新建短语", systemImage: "plus")
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
            } else {
                Button {
                    isMultiSelectMode.toggle()
                    if !isMultiSelectMode {
                        multiSelectedIDs.removeAll()
                    }
                } label: {
                    Image(systemName: isMultiSelectMode ? "checklist.checked" : "checklist")
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.glass)
                .tint(isMultiSelectMode ? .accentColor : nil)
                .help("多选合并粘贴模式")

                if isMultiSelectMode && !multiSelectedIDs.isEmpty {
                    Button("合并粘贴(\(multiSelectedIDs.count))") {
                        let chosen = multiSelectedIDs.compactMap { id in
                            service.items.first(where: { $0.id == id })
                        }
                        isMultiSelectMode = false
                        multiSelectedIDs.removeAll()
                        service.pasteMergedText(entries: chosen)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.small)
                }

                Button {
                    service.clearUnpinned()
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.glass)
                .help("清空所有未收藏记录")
            }

            Button {
                onOpenSettings?()
            } label: {
                Image(systemName: "gearshape")
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.glass)
            .help("剪贴板偏好设置")
        }
    }

    // MARK: - Second Row (Filter Pills + Source App Dropdown + Target App)

    private var filterAndTargetRow: some View {
        HStack(spacing: 8) {
            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    ForEach(FilterTab.allCases) { tab in
                        let isSelected = (selectedFilter == tab)
                        Button {
                            selectedFilter = tab
                            if tab == .snippets, selectedSnippetID == nil, let first = service.snippets.first {
                                selectSnippetForEdit(first)
                            }
                        } label: {
                            Text(tab.rawValue)
                                .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 5)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(isSelected ? .white : .primary)
                        .background(
                            Capsule()
                                .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.08))
                        )
                    }
                }
            }

            Spacer()

            if selectedFilter != .snippets {
                Menu {
                    Button("全部来源") {
                        selectedSourceApp = nil
                    }
                    Divider()
                    ForEach(service.distinctSourceApps, id: \.self) { appName in
                        Button(appName) {
                            selectedSourceApp = appName
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "square.3.layers.3d")
                        Text(selectedSourceApp ?? "全部来源")
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            HStack(spacing: 4) {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 10.5))
                Text("目标: \(service.targetAppName)")
                    .lineLimit(1)
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(maxWidth: 150, alignment: .trailing)
        }
    }

    // MARK: - Snippets Split Workspace (`{{date}}`, `{{time}}`, `{{datetime}}`, `{{clipboard}}`, `{{uuid}}`)

    private var snippetsSplitWorkspace: some View {
        HStack(spacing: 12) {
            // Left Snippets List
            Group {
                if filteredSnippets.isEmpty {
                    ContentUnavailableView(
                        "暂无快捷短语模板",
                        systemImage: "text.quote",
                        description: Text("点击右上角「新建短语」创建支持动态变量的常用模板")
                    )
                } else {
                    ScrollView {
                        LazyVStack(spacing: 5) {
                            ForEach(filteredSnippets) { snip in
                                let isSel = !isCreatingNewSnippet && (selectedSnippet?.id == snip.id)
                                HStack(spacing: 10) {
                                    Image(systemName: "bolt.horizontal.circle.fill")
                                        .font(.title3)
                                        .foregroundStyle(.cyan)
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(snip.title)
                                                .font(.system(size: 13.5, weight: .semibold))
                                                .lineLimit(1)
                                            if !snip.keyword.isEmpty {
                                                Text(snip.keyword)
                                                    .font(.system(size: 10.5, design: .monospaced))
                                                    .padding(.horizontal, 6)
                                                    .padding(.vertical, 1.5)
                                                    .background(RoundedRectangle(cornerRadius: 4).fill(.primary.opacity(0.1)))
                                                    .foregroundStyle(.cyan)
                                            }
                                        }
                                        Text(snip.content.replacingOccurrences(of: "\n", with: " "))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .fill(isSel ? Color.accentColor.opacity(0.16) : Color.clear)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                                .strokeBorder(isSel ? Color.accentColor : Color.clear, lineWidth: 1.4)
                                        )
                                )
                                .contentShape(Rectangle())
                                .onTapGesture(count: 2) {
                                    onClose?()
                                    service.expandAndPasteSnippet(snip)
                                }
                                .onTapGesture(count: 1) {
                                    selectSnippetForEdit(snip)
                                }
                            }
                        }
                        .padding(6)
                    }
                }
            }
            .frame(minWidth: 320, idealWidth: 350, maxWidth: 390)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.primary.opacity(0.05))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.08), lineWidth: 1))
            )

            // Right Snippet Editor & Dynamic Variable Live Preview
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(isCreatingNewSnippet ? "新建快捷短语模板" : "编辑快捷短语模板")
                        .font(.subheadline.bold())
                    Spacer()
                    Text("可用变量: {{date}} {{time}} {{datetime}} {{clipboard}} {{uuid}}")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    TextField("短语标题（如：日报抬头）", text: $draftSnippetTitle)
                        .textFieldStyle(.roundedBorder)
                    TextField("触发助记词（如 ;daily）", text: $draftSnippetKeyword)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 150)
                }

                TextEditor(text: $draftSnippetContent)
                    .font(.system(size: 13, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .textBackgroundColor)))
                    .frame(maxHeight: .infinity)

                let liveExpanded = SnippetVariableExpander.expand(
                    draftSnippetContent,
                    clipboardText: NSPasteboard.general.string(forType: .string)
                )
                VStack(alignment: .leading, spacing: 3) {
                    Text("实时变量展开预览：")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(liveExpanded.isEmpty ? "（输入模板内容查看展开结果）" : liveExpanded)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.cyan)
                        .lineLimit(2)
                }

                HStack(spacing: 8) {
                    Button {
                        let cleanTitle = draftSnippetTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !cleanTitle.isEmpty, !draftSnippetContent.isEmpty else { return }
                        let id = isCreatingNewSnippet ? UUID().uuidString : (selectedSnippet?.id ?? UUID().uuidString)
                        service.saveSnippet(
                            id: id,
                            title: cleanTitle,
                            keyword: draftSnippetKeyword.trimmingCharacters(in: .whitespacesAndNewlines),
                            content: draftSnippetContent
                        )
                        isCreatingNewSnippet = false
                        selectedSnippetID = id
                    } label: {
                        Label("保存短语", systemImage: "checkmark.circle.fill")
                    }
                    .buttonStyle(.glass)

                    if let current = selectedSnippet, !isCreatingNewSnippet {
                        Button {
                            onClose?()
                            service.expandAndPasteSnippet(current)
                        } label: {
                            Label("展开变量并粘贴到 \(service.targetAppName)", systemImage: "bolt.fill")
                        }
                        .buttonStyle(.glassProminent)

                        Spacer()

                        Button {
                            service.deleteSnippet(current.id)
                            if let next = service.snippets.first {
                                selectSnippetForEdit(next)
                            } else {
                                startCreatingSnippet()
                            }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.glass)
                    } else {
                        Spacer()
                    }
                }
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.primary.opacity(0.05))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.08), lineWidth: 1))
            )
        }
    }

    private func selectSnippetForEdit(_ snip: ClipboardSnippet) {
        isCreatingNewSnippet = false
        selectedSnippetID = snip.id
        draftSnippetTitle = snip.title
        draftSnippetKeyword = snip.keyword
        draftSnippetContent = snip.content
    }

    private func startCreatingSnippet() {
        isCreatingNewSnippet = true
        draftSnippetTitle = "新快捷短语"
        draftSnippetKeyword = ";snip"
        draftSnippetContent = "时间：{{datetime}}\n内容：{{clipboard}}"
    }

    // MARK: - Left Scrollable List Pane

    private var leftListPane: some View {
        Group {
            if filteredItems.isEmpty {
                ContentUnavailableView(
                    "暂无匹配的剪贴板记录",
                    systemImage: "clipboard",
                    description: Text("支持检索图片内 OCR 文字 · 已自动忽略密码管理器条目")
                )
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(Array(filteredItems.enumerated()), id: \.element.id) { index, entry in
                                listRowView(entry: entry, shortcutIndex: index < 9 ? index + 1 : nil)
                                    .id(entry.id)
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: selectedID) { _, newID in
                        if let newID {
                            withAnimation(.easeInOut(duration: 0.12)) {
                                proxy.scrollTo(newID, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.primary.opacity(0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(.primary.opacity(0.08), lineWidth: 1)
                )
        )
    }

    private func listRowView(entry: ClipboardEntry, shortcutIndex: Int?) -> some View {
        let isSelected = (selectedEntry?.id == entry.id)
        let isChecked = multiSelectedIDs.contains(entry.id)

        return HStack(spacing: 11) {
            if isMultiSelectMode {
                Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isChecked ? Color.accentColor : Color.secondary)
                    .font(.system(size: 16))
            }

            rowAvatar(for: entry)

            VStack(alignment: .leading, spacing: 4) {
                Text(entry.previewTitle)
                    .font(.system(size: 13.5, weight: .semibold))
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Text(entry.kind.label)
                        .foregroundStyle(entry.kind == .link ? Color.blue : Color.secondary)
                        .fontWeight(entry.kind == .link ? .semibold : .regular)

                    if let icon = ClipboardService.appIcon(forBundleID: entry.sourceBundleID) {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 12, height: 12)
                    }

                    if let app = entry.sourceAppName {
                        Text(app)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    if entry.hasRichFormat {
                        Text("原格式")
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 4).fill(.primary.opacity(0.1)))
                            .foregroundStyle(.secondary)
                    }

                    if entry.kind == .image, let ocr = entry.ocrText, !ocr.isEmpty {
                        Text("已OCR")
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color.cyan.opacity(0.15)))
                            .foregroundStyle(.cyan)
                    }

                    if entry.isPinned {
                        Image(systemName: "star.fill")
                            .font(.system(size: 9.5))
                            .foregroundStyle(.yellow)
                    }
                }
                .font(.system(size: 11.5))
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 6) {
                    if let shortcutIndex {
                        Text("⌘\(shortcutIndex)")
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 5).fill(.primary.opacity(0.1)))
                            .foregroundStyle(.secondary)
                    }
                    Text(relativeChineseTime(entry.createdAt))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                )
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            selectedID = entry.id
            triggerPaste(entry: entry, plainOnly: false)
        }
        .onTapGesture(count: 1) {
            selectedID = entry.id
            transformedPreviewText = nil
            transformedLabel = nil
            if isMultiSelectMode {
                if let idx = multiSelectedIDs.firstIndex(of: entry.id) {
                    multiSelectedIDs.remove(at: idx)
                } else {
                    multiSelectedIDs.append(entry.id)
                }
            }
        }
    }

    @ViewBuilder
    private func rowAvatar(for entry: ClipboardEntry) -> some View {
        ZStack(alignment: .bottomTrailing) {
            switch entry.kind {
            case .image:
                if let img = service.loadDecryptedImage(for: entry) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 36, height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    fallbackAvatarIcon(entry.kind.icon)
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
                if let appIcon = ClipboardService.appIcon(forBundleID: entry.sourceBundleID) {
                    Image(nsImage: appIcon)
                        .resizable()
                        .frame(width: 34, height: 34)
                } else {
                    fallbackAvatarIcon(entry.kind.icon)
                }
            }

            if entry.kind != .image && entry.kind != .color {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 15, height: 15)
                    .overlay(
                        Image(systemName: entry.kind.icon)
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                    )
                    .offset(x: 3, y: 3)
            }
        }
        .frame(width: 38, height: 38)
    }

    private func fallbackAvatarIcon(_ symbol: String) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(.primary.opacity(0.08))
            .frame(width: 36, height: 36)
            .overlay(
                Image(systemName: symbol)
                    .font(.system(size: 16))
                    .foregroundStyle(.tint)
            )
    }

    // MARK: - Right Detail Preview Pane

    private var rightDetailPane: some View {
        Group {
            if let entry = selectedEntry {
                VStack(alignment: .leading, spacing: 12) {
                    detailHeader(for: entry)

                    detailContextBar(for: entry)

                    detailBody(for: entry)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                    Text(detailMetricsString(for: entry))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)

                    detailFooterActions(for: entry)
                }
                .padding(16)
            } else {
                ContentUnavailableView("选择左侧条目查看详情", systemImage: "sidebar.right")
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.primary.opacity(0.05))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(.primary.opacity(0.08), lineWidth: 1)
                )
        )
    }

    private func detailHeader(for entry: ClipboardEntry) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: entry.kind.icon)
                    .font(.system(size: 11))
                Text(entry.kind.label)
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(.blue)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(.primary.opacity(0.08)))

            if let app = entry.sourceAppName {
                HStack(spacing: 5) {
                    if let icon = ClipboardService.appIcon(forBundleID: entry.sourceBundleID) {
                        Image(nsImage: icon)
                            .resizable()
                            .frame(width: 14, height: 14)
                    }
                    Text("来自 \(app)")
                        .font(.system(size: 12, weight: .medium))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(.primary.opacity(0.08)))
            }

            Spacer()

            Text(relativeChineseTime(entry.createdAt))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            Menu {
                ForEach(["代码片段", "常用链接", "设计灵感", "工作文档"], id: \.self) { tag in
                    Button(entry.pinboardTag == tag ? "✓ \(tag)" : tag) {
                        service.setPinboardTag(tag, for: entry)
                    }
                }
                if entry.pinboardTag != nil {
                    Divider()
                    Button("清除收藏分组") {
                        service.setPinboardTag(nil, for: entry)
                    }
                }
            } label: {
                Label(entry.pinboardTag ?? "分组", systemImage: "tag")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .controlSize(.mini)

            Button {
                service.enqueueToPasteStack(entry)
            } label: {
                Label("入队", systemImage: "text.badge.plus")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(.glass)
            .controlSize(.mini)
            .help("加入 FIFO 粘贴队列，使用 ⌥⇧V 按顺序粘贴")

            Button {
                service.togglePin(entry)
            } label: {
                Image(systemName: entry.isPinned ? "star.fill" : "star")
                    .font(.system(size: 15))
                    .foregroundStyle(entry.isPinned ? .yellow : .secondary)
            }
            .buttonStyle(.plain)
            .help("收藏 / 置顶 (⌘P)")
        }
    }

    @ViewBuilder
    private func detailContextBar(for entry: ClipboardEntry) -> some View {
        let fullText = service.loadFullText(for: entry)
        switch entry.kind {
        case .text:
            if let text = fullText, !text.isEmpty {
                smartTextTransformStrip(for: text)
            }
        case .link:
            if let text = fullText?.trimmingCharacters(in: .whitespacesAndNewlines),
               let url = URL(string: text) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Image(systemName: "safari")
                            .font(.title3)
                            .foregroundStyle(.blue)
                        Text(url.host ?? text)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                        Spacer()
                        Button("在浏览器打开") {
                            NSWorkspace.shared.open(url)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(.primary.opacity(0.07))
                    )
                    smartTextTransformStrip(for: text)
                }
            }
        case .image:
            if let img = service.loadDecryptedImage(for: entry) {
                HStack(spacing: 8) {
                    Button {
                        PinnedImageManager.shared.pin(image: img)
                        onClose?()
                    } label: {
                        Label("置顶贴图", systemImage: "pin")
                    }
                    Button {
                        if let tempURL = service.exportTempPreviewImageURL(for: entry) {
                            ImageViewerCoordinator.shared.openImage(at: tempURL)
                            onClose?()
                        }
                    } label: {
                        Label("看图器打开", systemImage: "photo")
                    }
                    Button {
                        if let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                            CaptureTableExtractorCoordinator.shared.extractAndPresent(cgImage: cg)
                            onClose?()
                        }
                    } label: {
                        Label("识别表格", systemImage: "tablecells")
                    }
                    Button {
                        if let ocr = entry.ocrText, !ocr.isEmpty {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(ocr, forType: .string)
                        } else if let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                            Task { @MainActor in
                                if let res = try? await VisionOCRService.recognizeTextAndCodes(from: cg),
                                   !res.fullText.isEmpty {
                                    service.updateEntryOCRText(entryID: entry.id, ocrText: res.fullText)
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(res.fullText, forType: .string)
                                }
                            }
                        }
                    } label: {
                        Label("复制图片内文字", systemImage: "text.viewfinder")
                    }
                    Spacer()
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        case .file:
            if let firstPath = fullText?.split(separator: "\n").first {
                let fileURL = URL(fileURLWithPath: String(firstPath))
                HStack(spacing: 10) {
                    Image(systemName: "doc.fill")
                        .foregroundStyle(.blue)
                    Text(fileURL.lastPathComponent)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Spacer()
                    Button("在访达中显示") {
                        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.primary.opacity(0.07))
                )
            }
        default:
            EmptyView()
        }
    }

    private func smartTextTransformStrip(for sourceText: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Button {
                        if qrCodePreviewImage != nil {
                            qrCodePreviewImage = nil
                        } else {
                            qrCodePreviewImage = ClipboardQRGenerator.generateQRImage(from: String(sourceText.prefix(2000)), dimension: 180)
                        }
                    } label: {
                        Label("二维码", systemImage: "qrcode")
                    }
                    .buttonStyle(.glass)
                    .controlSize(.mini)

                    Button {
                        Task { @MainActor in
                            transformedLabel = "离线 AI 智能清洗"
                            transformedPreviewText = await PrismOnDeviceAIService.cleanClipboardTextOffline(sourceText)
                        }
                    } label: {
                        Label("AI 清洗", systemImage: "sparkles")
                    }
                    .buttonStyle(.glass)
                    .controlSize(.mini)

                    ForEach(ClipboardTextTransformer.Transform.allCases) { tf in
                        Button(tf.rawValue) {
                            if let result = ClipboardTextTransformer.apply(tf, to: sourceText) {
                                transformedPreviewText = result
                                transformedLabel = tf.rawValue
                            }
                        }
                        .buttonStyle(.glass)
                        .controlSize(.mini)
                    }
                }
            }

            if let qrImg = qrCodePreviewImage {
                HStack(spacing: 12) {
                    Image(nsImage: qrImg)
                        .resizable()
                        .interpolation(.none)
                        .frame(width: 96, height: 96)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 6) {
                        Text("本机离线生成高清二维码（手机可直接扫码）")
                            .font(.caption.weight(.semibold))
                        HStack(spacing: 6) {
                            Button("置顶贴图到桌面") {
                                PinnedImageManager.shared.pin(image: qrImg)
                                onClose?()
                            }
                            .buttonStyle(.glassProminent)
                            .controlSize(.mini)

                            Button("复制二维码图片") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.writeObjects([qrImg])
                            }
                            .buttonStyle(.glass)
                            .controlSize(.mini)

                            Button("收起") {
                                qrCodePreviewImage = nil
                            }
                            .buttonStyle(.plain)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.07)))
            }

            if let preview = transformedPreviewText, let label = transformedLabel {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label("智能变换：\(label)", systemImage: "wand.and.stars")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.cyan)
                        Spacer()
                        Button("粘贴结果") {
                            onClose?()
                            service.pastePlainString(preview)
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.mini)

                        Button("关闭") {
                            transformedPreviewText = nil
                            transformedLabel = nil
                        }
                        .buttonStyle(.plain)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    }

                    Text(preview)
                        .font(.system(size: 11.5, design: .monospaced))
                        .lineLimit(4)
                        .textSelection(.enabled)
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.07)))
            }
        }
    }

    @ViewBuilder
    private func detailBody(for entry: ClipboardEntry) -> some View {
        let fullText = service.loadFullText(for: entry)
        switch entry.kind {
        case .image:
            VStack(alignment: .leading, spacing: 8) {
                if let img = service.loadDecryptedImage(for: entry) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                if let ocr = entry.ocrText, !ocr.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("已自动索引图片内文字 (可直接搜索或选中复制)：")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.cyan)
                        ScrollView {
                            Text(ocr)
                                .font(.system(size: 11.5))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 68)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
                }
            }
        case .color:
            let hex = fullText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "#888888"
            VStack(alignment: .leading, spacing: 10) {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(colorFromHex(hex))
                    .frame(height: 92)
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(.white.opacity(0.28), lineWidth: 1)
                    )
                Text(hex.uppercased())
                    .font(.system(size: 18, weight: .bold, design: .monospaced))
                    .textSelection(.enabled)

                VStack(alignment: .leading, spacing: 6) {
                    ForEach(ClipboardColorConverter.formats(forHex: hex), id: \.label) { fmt in
                        HStack {
                            Text(fmt.label)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 58, alignment: .leading)
                            Text(fmt.value)
                                .font(.system(size: 11.5, design: .monospaced))
                                .lineLimit(1)
                                .textSelection(.enabled)
                            Spacer()
                            Button("复制粘贴") {
                                onClose?()
                                service.pastePlainString(fmt.value)
                            }
                            .buttonStyle(.glass)
                            .controlSize(.mini)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor)))
                    }
                }
            }
        default:
            ScrollView {
                Text(fullText ?? entry.previewTitle)
                    .font(entry.kind == .link ? .system(size: 14, design: .monospaced) : .system(size: 13.5))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        }
    }

    private func detailFooterActions(for entry: ClipboardEntry) -> some View {
        HStack(spacing: 8) {
            Button {
                triggerPaste(entry: entry, plainOnly: false)
            } label: {
                Label(
                    entry.hasRichFormat
                        ? "粘贴原格式到 \(service.targetAppName)"
                        : "粘贴到 \(service.targetAppName)",
                    systemImage: "doc.on.clipboard.fill"
                )
                .lineLimit(1)
            }
            .buttonStyle(.glassProminent)

            Button(entry.kind == .image && (entry.ocrText?.isEmpty == false) ? "粘贴图片文字" : "纯文本粘贴") {
                triggerPaste(entry: entry, plainOnly: true)
            }
            .buttonStyle(.glass)

            Button("模拟键入") {
                let txt = service.loadFullText(for: entry) ?? entry.ocrText ?? entry.previewTitle
                onClose?()
                service.autoTypeToActiveApp(text: txt)
            }
            .buttonStyle(.glass)
            .help("模拟键盘逐字输入 (⇧↩)，突破禁粘贴密码框与远程桌面限制")

            Button("仅复制") {
                if let onCopyOnly {
                    onCopyOnly(entry)
                } else {
                    service.copyOnly(entry: entry)
                }
            }
            .buttonStyle(.glass)

            Spacer()

            Button {
                service.togglePin(entry)
            } label: {
                Label(entry.isPinned ? "已收藏" : "收藏", systemImage: entry.isPinned ? "star.fill" : "star")
            }
            .buttonStyle(.glass)

            Button {
                service.delete(entry)
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.glass)
            .help("删除 (⌘⌫)")
        }
    }

    // MARK: - Bottom Keyboard Legend Bar

    private var bottomKeyboardLegendBar: some View {
        HStack(spacing: 12) {
            keyHint("↑↓", "选择")
            keyHint("↩", selectedFilter == .snippets ? "展开短语粘贴" : "原格式粘贴")
            keyHint("⌥↩", "纯文本/OCR")
            keyHint("⇧↩", "模拟逐字键入")
            keyHint("⌘1-9", "快贴")
            keyHint("⌘P", "收藏")
            keyHint("⌘⌫", "删除")
            keyHint("Tab", "切标签")
            Spacer()
            keyHint("Esc", "关闭")
        }
    }

    private func keyHint(_ keys: String, _ label: String) -> some View {
        HStack(spacing: 4) {
            Text(keys)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4).fill(.primary.opacity(0.1)))
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Hidden Shortcut Bridges (⌘1-9, ⌘P, ⌘⌫)

    private var keyboardShortcutBridges: some View {
        Group {
            Button("") {
                if let entry = selectedEntry { service.togglePin(entry) }
            }
            .keyboardShortcut("p", modifiers: .command)

            Button("") {
                if let entry = selectedEntry { service.delete(entry) }
            }
            .keyboardShortcut(.delete, modifiers: .command)

            ForEach(1...9, id: \.self) { num in
                Button("") {
                    if selectedFilter == .snippets {
                        if filteredSnippets.indices.contains(num - 1) {
                            onClose?()
                            service.expandAndPasteSnippet(filteredSnippets[num - 1])
                        }
                    } else if filteredItems.indices.contains(num - 1) {
                        triggerPaste(entry: filteredItems[num - 1], plainOnly: false)
                    }
                }
                .keyboardShortcut(KeyEquivalent(Character("\(num)")), modifiers: .command)
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
    }

    // MARK: - Helpers

    private func moveSelection(delta: Int) {
        guard !filteredItems.isEmpty else { return }
        if let cur = selectedID, let idx = filteredItems.firstIndex(where: { $0.id == cur }) {
            let next = min(max(idx + delta, 0), filteredItems.count - 1)
            selectedID = filteredItems[next].id
        } else {
            selectedID = filteredItems.first?.id
        }
    }

    private func moveSnippetSelection(delta: Int) {
        guard !filteredSnippets.isEmpty else { return }
        if let cur = selectedSnippetID, let idx = filteredSnippets.firstIndex(where: { $0.id == cur }) {
            let next = min(max(idx + delta, 0), filteredSnippets.count - 1)
            selectSnippetForEdit(filteredSnippets[next])
        } else if let first = filteredSnippets.first {
            selectSnippetForEdit(first)
        }
    }

    private func cycleFilterTab() {
        let all = FilterTab.allCases
        if let idx = all.firstIndex(of: selectedFilter) {
            selectedFilter = all[(idx + 1) % all.count]
        }
    }

    private func triggerPaste(entry: ClipboardEntry, plainOnly: Bool) {
        if let onSelectPaste {
            onSelectPaste(entry, plainOnly)
        } else {
            service.pasteToActiveApp(entry: entry, plainTextOnly: plainOnly)
        }
    }

    private func detailMetricsString(for entry: ClipboardEntry) -> String {
        switch entry.kind {
        case .image:
            if let path = entry.mediaPath,
               let attrs = try? FileManager.default.attributesOfItem(atPath: path),
               let size = attrs[.size] as? Int64 {
                let encTag = PrismSettings.shared.clipboardLocalEncryptionEnabled ? " · AES-256 加密存储" : ""
                return "\(entry.previewTitle) · \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))\(encTag)"
            }
            return entry.previewTitle
        case .file:
            let count = entry.textContent?.split(separator: "\n").count ?? 1
            return "共 \(count) 个本地文件路径"
        default:
            let count = (entry.textContent ?? entry.previewTitle).count
            return "\(count) 字符"
        }
    }

    private func relativeChineseTime(_ date: Date) -> String {
        let diff = Int(Date().timeIntervalSince(date))
        if diff < 60 { return "刚刚" }
        if diff < 3600 { return "\(diff / 60) 分钟前" }
        if diff < 86400 { return "\(diff / 3600) 小时前" }
        return "\(diff / 86400) 天前"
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

//
//  ContentView.swift
//  R-Markdown
//
//  主视图：三栏（大纲 + 编辑 + 预览），v2 改用自建可拖拽分隔 PaneSplitView。
//  - 大纲点击 → outlineJump → 编辑栏定位行 + 预览栏定位 data-source-line
//  - 编辑实时预览：防抖 250ms 渲染 HTML（增量替换 body）
//  - v2：字号缩放、栏显隐、主题切换（顶栏 TitleBar 驱动 Preferences）
//  - v3：每窗口一份 AppModel（多窗口各自打开不同文件）；空状态可直接新建编辑；
//       双击 .md 关联打开路由到新窗口（本窗口空闲则就地打开）
//  - v1.4：顶部统一搜索栏（SearchController，每窗口一份）：两栏高亮 + 大纲按本节有匹配过滤
//

import AppKit
import QuartzCore
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {

    /// 本窗口的文档状态（多窗口各自独立；全局共享的只有 Preferences）。
    @State private var appModel = AppModel()
    /// 本窗口的统一搜索（v1.4）。
    @State private var search = SearchController()
    @Environment(Preferences.self) private var preferences
    @Environment(\.openWindow) private var openWindow

    /// 文件窗口的窗口值（WindowGroup(for: URL.self) 注入）：仅用于冷启动 / 状态恢复时
    /// 打开对应文件；空白窗口传 .constant(nil)。不回写（回写会改窗口身份，风险大于收益）。
    @Binding var windowURL: URL?

    /// 空状态下点「新建」后进入编辑（本窗口从零开始写作，⌘S 时命名落盘）。
    @State private var startedNewDocument = false

    @State private var renderedHTML: String = ""
    @State private var outline: [OutlineItem] = []
    @State private var outlineJump: OutlineJump?
    @State private var editorScrollLine: Int?
    @State private var previewScrollLine: Int?
    @State private var debounceTask: Task<Void, Never>?
    @State private var selectedOutlineLine: Int?
    /// 本窗口的三栏显隐（PaneVisibility.storage）；onAppear 时用 Preferences 的最后设置初始化。
    /// 用 SceneStorage 而非 @State：随窗口状态恢复，重启后各窗口还是各自的布局。
    @SceneStorage("panes") private var paneStorage = ""

    private var panes: PaneVisibility {
        PaneVisibility(storage: paneStorage) ?? preferences.panes
    }

    init(windowURL: Binding<URL?> = .constant(nil)) {
        _windowURL = windowURL
    }

    /// 空白状态：未打开文件且无内容（也未点过「新建」）。
    private var isBlank: Bool {
        appModel.document.fileURL == nil && appModel.document.text.isEmpty
    }

    var body: some View {
        Group {
            if isBlank && !startedNewDocument {
                EmptyStateView(onNewDocument: { startedNewDocument = true })
            } else {
                splitView
            }
        }
        // 系统关联 / 双击 .md 打开：空闲窗口就地打开，否则路由到新窗口
        .onOpenURL { url in
            handleOpenURL(url)
        }
        // 外部打开事件交给已有窗口：默认 SwiftUI 会先新建一个窗口再投递，空白窗口永远收不到。
        // 空白窗口优先接收（就地打开）；其他窗口收到后由 handleOpenURL 转开新窗口。
        .handlesExternalEvents(preferring: isBlank && !startedNewDocument ? ["*"] : [], allowing: ["*"])
        // 拖拽打开（混合式策略：在目标窗口内替换）
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
            return true
        }
        // 文件切换：立即渲染 + 记录到最近文件
        .onChange(of: appModel.document.fileURL) { _, newValue in
            selectedOutlineLine = nil
            debounceTask?.cancel()
            renderPreview()
            if let url = newValue { preferences.addRecent(url) }
        }
        // 编辑：防抖后渲染（实时预览，避免每次按键全量解析）
        .onChange(of: appModel.document.text) { _, newValue in
            scheduleRender()
            search.update(text: newValue)
        }
        .onAppear {
            preferences.applyAppearance()
            search.update(text: appModel.document.text)
            // 新窗口：此刻就把「最后一次设置」存成本窗口自己的，之后别的窗口再切不影响它
            if paneStorage.isEmpty { paneStorage = preferences.panes.storage }
            // 文件窗口冷启动 / 状态恢复：用窗口值打开文档（此后 ⌘O 等替换不走这里）
            if let url = windowURL, appModel.document.fileURL == nil {
                appModel.open(url: url)
            } else {
                renderPreview()
            }
        }
        // 菜单命令（⌘O / ⌘S / ⌘W）定位 key window 的 model
        .focusedSceneValue(\.appModel, appModel)
        .focusedSceneValue(\.searchController, search)
        // 错误提示
        .alert(
            "Something Went Wrong",
            isPresented: Binding(
                get: { appModel.loadError != nil },
                set: { if !$0 { appModel.loadError = nil } }
            )
        ) {
            Button("OK") { appModel.loadError = nil }
        } message: {
            Text(appModel.loadError ?? "")
        }
        // 外部修改：有未保存改动时提示，避免静默丢失
        .alert(
            "File Changed by Another App",
            isPresented: Binding(
                // setter 只收起提示，停 / 恢复监视交给按钮 action：SwiftUI 点任一按钮都会
                // 回写 false，若 setter 也停监视，「重新加载」恢复的监视可能被紧随其后的它停掉。
                get: { appModel.pendingExternalReload },
                set: { if !$0 { appModel.pendingExternalReload = false } }
            )
        ) {
            Button("Reload", role: .destructive) { appModel.confirmExternalReload() }
            Button("Keep My Changes", role: .cancel) { appModel.dismissExternalReload() }
        } message: {
            Text(appModel.pendingExternalReloadMessage)
        }
        // 文件被移动 / 删除，或重载失败
        .alert(
            "File Unavailable",
            isPresented: Binding(
                get: { appModel.externalFileError != nil },
                set: { if !$0 { appModel.externalFileError = nil } }
            )
        ) {
            Button("OK") { appModel.externalFileError = nil }
        } message: {
            Text(appModel.externalFileError ?? "")
        }
        // 脏标记：用系统 NSWindow.isDocumentEdited（关闭按钮红点），随 isDirty 自动更新
        .background(DocumentDirtyIndicator(isDirty: appModel.document.isDirty))
        // 隐藏标题栏默认显示的应用名（文件名已由 toolbar principal 居中展示）；
        // window.title 仍写文件名，供 Mission Control / Dock 悬停识别
        .background(WindowTitleHider(title: appModel.document.displayName))
        // 关窗保护：红点劫持（脏确认）+ window ↔ model 注册（⌘W / ⌘Q 用）
        .background(WindowCloseGuard(appModel: appModel))
    }

    /// 大纲：搜索中只留本节有匹配的标题。
    private var displayedOutline: [OutlineItem] {
        search.isActive ? OutlineFilter.filter(outline, matchLines: search.matchLines) : outline
    }

    /// 三栏布局 + 顶部搜索栏。
    private var splitView: some View {
        VStack(spacing: 0) {
            if search.isVisible {
                SearchBar(search: search)
            }
            panesView
        }
        .toolbar { toolbarContent }
    }

    private var panesView: some View {
        PaneSplitView(
            showOutline: panes.outline,
            showEditor: panes.editor,
            showPreview: panes.preview
        ) {
            OutlineView(
                items: displayedOutline,
                fontScale: preferences.fontScale,
                selectedLine: selectedOutlineLine
            ) { line in
                selectedOutlineLine = line
                outlineJump = OutlineJump(line: line, serial: (outlineJump?.serial ?? 0) + 1)
            }
        } editor: {
            EditorTextView(
                text: textBinding,
                outlineJump: outlineJump,
                previewScrollLine: previewScrollLine,
                fontScale: preferences.fontScale,
                onEditorScroll: { editorScrollLine = $0 },
                search: search,
                searchHighlight: search.highlight
            )
        } preview: {
            PreviewWebView(
                html: renderedHTML,
                baseURL: LocalImageSchemeHandler.baseURL(forDocument: appModel.document.fileURL),
                outlineJump: outlineJump,
                editorScrollLine: editorScrollLine,
                fontScale: preferences.fontScale,
                searchHighlight: search.highlight,
                onPreviewScroll: { previewScrollLine = $0 },
                onOpenMarkdown: { url, replace in openFile(url, replacing: replace) }
            )
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        // 居中文件名（principal 随窗口宽度真居中，SwiftUI 原生驱动，自动随状态更新）
        ToolbarItem(placement: .principal) {
            HStack(spacing: Layout.titlebarDotSpacing) {
                Text(appModel.document.displayName)
                    .font(.system(size: Typography.chromeSize, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                // 未保存修改时文件名旁显示强调色圆点（明显提示；
                // 系统红点另由 NSWindow.isDocumentEdited 保留）
                if appModel.document.isDirty {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: Layout.titlebarDotSize, height: Layout.titlebarDotSize)
                }
            }
            .padding(.horizontal, Layout.titlebarNamePadding)
            .help(appModel.document.fileURL?.path ?? "")
        }
        // 右侧栏开关 + 主题
        ToolbarItemGroup(placement: .primaryAction) {
            paneToggle(.outline, label: "Outline", help: "Show or hide the outline", systemImage: "sidebar.left")
            paneToggle(.editor, label: "Editor", help: "Show or hide the editor", systemImage: "square.and.pencil")
            paneToggle(.preview, label: "Preview", help: "Show or hide the preview", systemImage: "eye")
            Divider()
            themeMenu
        }
    }

    // MARK: 标题栏（栏开关 + 主题）

    /// 栏开关：Toggle(.button) 显示当前开/关高亮态；绑定走带常驻约束的 toggle 方法。
    private func paneToggle(
        _ pane: PaneVisibility.Pane,
        label: LocalizedStringKey,
        help: LocalizedStringKey,
        systemImage: String
    ) -> some View {
        Toggle(isOn: paneBinding(pane)) {
            Label(label, systemImage: systemImage)
        }
        .toggleStyle(.button)
        .help(help)
    }

    /// 栏显隐绑定：只改本窗口（编辑 / 预览至少其一常驻），同时记为新窗口的初始值。
    private func paneBinding(_ pane: PaneVisibility.Pane) -> Binding<Bool> {
        Binding(
            get: { panes[pane] },
            set: { _ in
                var updated = panes
                updated.toggle(pane)
                paneStorage = updated.storage
                preferences.panes = updated
            }
        )
    }

    /// 主题切换（浅色 / 深色 / 跟随系统）。
    private var themeMenu: some View {
        Menu {
            Picker("Appearance", selection: appearanceBinding) {
                ForEach(AppearanceMode.allCases, id: \.self) { mode in
                    Label(mode.label, systemImage: mode.systemImage).tag(mode)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Appearance", systemImage: preferences.appearance.systemImage)
        }
        .help("Change the appearance")
    }

    private var appearanceBinding: Binding<AppearanceMode> {
        Binding(
            get: { preferences.appearance },
            set: { preferences.appearance = $0 }
        )
    }

    // MARK: 绑定与渲染

    /// 编辑实时预览防抖间隔（~250ms）。
    private static let previewDebounceNanos: UInt64 = 250_000_000

    /// 外部打开去重窗口：同一 URL 短时间内视为同一次打开事件。
    private static let openDedupeWindow: CFTimeInterval = 0.5

    /// 外部打开（Finder 双击 / Dock / 关联）：空闲窗口就地打开；有内容的窗口路由新窗口。
    /// SwiftUI 可能向多个窗口的 onOpenURL 分发同一事件，去重保证只处理一次。
    private func handleOpenURL(_ url: URL) {
        guard Self.claimOpenEvent(url) else { return }
        // 已有窗口开着这个文件：聚焦它（不让空白窗口再开一份）
        if let window = WindowRegistry.window(showing: url) {
            window.makeKeyAndOrderFront(nil)
            return
        }
        openFile(url, replacing: isBlank && !startedNewDocument)
    }

    /// 打开文件：替换本窗口文档（替换前 AppModel 做脏确认），或交给新窗口（同 URL 幂等聚焦）。
    private func openFile(_ url: URL, replacing: Bool) {
        if replacing {
            appModel.open(url: url)
        } else if let window = WindowRegistry.window(showing: url) {
            window.makeKeyAndOrderFront(nil)
        } else {
            openWindow(value: url)
        }
    }

    /// 去重守卫：dedupeWindow 内同 URL 只放行一次。
    private static func claimOpenEvent(_ url: URL) -> Bool {
        struct Ledger {
            // onOpenURL 始终在主线程，无需锁
            static var last: (url: URL, at: CFTimeInterval) = (URL(fileURLWithPath: "/"), 0)
        }
        let now = CACurrentMediaTime()
        if url == Ledger.last.url, now - Ledger.last.at < openDedupeWindow { return false }
        Ledger.last = (url, now)
        return true
    }

    private var textBinding: Binding<String> {
        Binding(
            get: { appModel.document.text },
            set: { appModel.document.text = $0 }
        )
    }

    /// 渲染 HTML + 提取大纲（同一份源码，行号对齐）。
    private func renderPreview() {
        let text = appModel.document.text
        renderedHTML = HTMLVisitor.render(text)
        outline = OutlineExtractor.extract(from: text)
    }

    /// 防抖：编辑停止 250ms 后再渲染，避免每次按键全量解析长文档卡顿。
    private func scheduleRender() {
        debounceTask?.cancel()
        debounceTask = Task {
            try? await Task.sleep(nanoseconds: Self.previewDebounceNanos)
            guard !Task.isCancelled else { return }
            renderPreview()
        }
    }

    /// 处理拖入的文件 URL（仅接受 .md / .markdown）。
    /// 第一个在本窗口替换（混合式策略）；其余各开新窗口——逐个替换会只剩最后一个，还会连弹脏确认。
    private func handleDrop(_ providers: [NSItemProvider]) {
        for (index, provider) in providers.enumerated() {
            _ = provider.loadObject(ofClass: URL.self) { item, _ in
                guard let url = item, AppModel.isMarkdown(url) else { return }
                Task { @MainActor in openFile(url, replacing: index == 0) }
            }
        }
    }
}

/// 空状态：装饰插画 + 引导拖拽 / ⌘O 打开 / 新建空白文档。
private struct EmptyStateView: View {
    var onNewDocument: () -> Void

    var body: some View {
        VStack(spacing: Spacing.emptyStateStack) {
            EmptyStateArtwork()
            Text("Drop a .md file here, or press ⌘O to open one")
                .font(.system(size: Typography.baseSize))
                .foregroundStyle(.secondary)
            Button(action: onNewDocument) {
                Label("New Document", systemImage: "square.and.pencil")
            }
            .padding(.top, Spacing.defaultStack)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: 空状态装饰插画

/// 一张倾斜的『Markdown 文档』拟物插画：纸张上用色块 / 线条模拟标题、正文、
/// 代码块、列表，呼应工具本身；背景再错落一张露角的纸增加层次。
///
/// 全部语义色（`.controlBackground` / `.separator` / `.secondary` / `Color.accentColor`），
/// 随浅 / 深主题自动适配；尺寸收口到 `Layout`、透明度收口到 `EmptyStateTint`，无硬编码。
private struct EmptyStateArtwork: View {
    /// 纸张宽（整体随此值等比缩放）。
    private let w = Layout.emptyStateArtWidth
    /// 纸张高（A4 比例略矮，视觉更稳）。
    private var h: CGFloat { w * 1.32 }
    /// 纸张内边距；内容可用宽 = w − 2·pad，所有 fraction 须 < (1 − 2·pad/w)。
    private var pad: CGFloat { w * 0.09 }

    var body: some View {
        ZStack {
            // 背景错落纸：偏移 + 反向旋转，露出一角
            paper(content: false)
                .offset(x: w * 0.14, y: w * 0.15)
                .rotationEffect(.degrees(-Layout.emptyStateArtRotation))
                .opacity(EmptyStateTint.leafAlpha)
            // 前景主纸：完整文档内容 + 投影
            paper(content: true)
                .rotationEffect(.degrees(Layout.emptyStateArtRotation))
                .shadow(color: .primary.opacity(EmptyStateTint.shadowAlpha),
                        radius: Layout.emptyStateShadowRadius,
                        y: Layout.emptyStateShadowY)
        }
        // 给旋转 / 错落留出余量，避免裁切
        .frame(width: w * 1.5, height: h * 1.3)
    }

    /// 单张文档纸。`content=true` 画完整 Markdown 结构；`false` 仅几条线（背景纸多被遮挡）。
    @ViewBuilder
    private func paper(content: Bool) -> some View {
        VStack(alignment: .leading, spacing: w * 0.052) {
            // H1 标题块（强调色胶囊）
            bar(width: w * 0.58, height: w * 0.052,
                color: Color.accentColor.opacity(EmptyStateTint.headingAlpha),
                corner: w * 0.026)
            if content {
                textLine(fraction: 0.74)
                textLine(fraction: 0.62)
                codeBlock()
                bullet(fraction: 0.60)
                bullet(fraction: 0.46)
                textLine(fraction: 0.70)
            } else {
                textLine(fraction: 0.70)
                textLine(fraction: 0.54)
                textLine(fraction: 0.66)
            }
        }
        .padding(pad)
        .frame(width: w, height: h, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: w * 0.06, style: .continuous)
                .fill(Color(.controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: w * 0.06, style: .continuous)
                .strokeBorder(Color(.separatorColor), lineWidth: 0.5)
        )
    }

    /// 代码块：淡背景 + 三行等宽短条。
    private func codeBlock() -> some View {
        let lineFractions: [CGFloat] = [0.62, 0.46, 0.70]
        return VStack(alignment: .leading, spacing: w * 0.034) {
            ForEach(Array(lineFractions.enumerated()), id: \.offset) { _, frac in
                bar(width: w * frac, height: w * 0.022,
                    color: Color.secondary.opacity(EmptyStateTint.codeLineAlpha),
                    corner: w * 0.006)
            }
        }
        .padding(w * 0.05)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: w * 0.03, style: .continuous)
                .fill(Color.secondary.opacity(EmptyStateTint.codeBgAlpha))
        )
    }

    /// 列表项：强调色圆点 + 短线。
    private func bullet(fraction: CGFloat) -> some View {
        HStack(spacing: w * 0.034) {
            Circle()
                .fill(Color.accentColor.opacity(EmptyStateTint.bulletAlpha))
                .frame(width: w * 0.028, height: w * 0.028)
            textLine(fraction: fraction)
        }
    }

    /// 正文横线：固定细高，长度按纸张宽比例取。
    private func textLine(fraction: CGFloat) -> some View {
        bar(width: w * fraction, height: max(2, w * 0.016),
            color: Color.secondary.opacity(EmptyStateTint.textLineAlpha),
            corner: w * 0.008)
    }

    /// 通用圆角色条。
    private func bar(width: CGFloat, height: CGFloat, color: Color, corner: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(color)
            .frame(width: width, height: height)
    }
}

/// 把脏状态同步到 NSWindow.isDocumentEdited（关闭按钮红点）。
/// 仅读取 window 设属性，不移动视图、不影响 SwiftUI 层级。
private struct DocumentDirtyIndicator: NSViewRepresentable {
    let isDirty: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            nsView.window?.isDocumentEdited = isDirty
        }
    }
}

/// 隐藏标题栏的窗口标题（SwiftUI 默认显示应用名）：`titleVisibility = .hidden`，
/// 工具栏与居中文件名（principal）不受影响。`window.title` 仍写文件名，
/// Mission Control / Dock 悬停用它识别窗口。与 DocumentDirtyIndicator 同款模式：
/// 仅设属性，异步等 view 入窗。
private struct WindowTitleHider: NSViewRepresentable {
    let title: String

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let window = nsView.window else { return }
            window.titleVisibility = .hidden
            window.title = title
        }
    }
}

#Preview {
    ContentView()
        .environment(AppModel())
        .environment(Preferences())
}

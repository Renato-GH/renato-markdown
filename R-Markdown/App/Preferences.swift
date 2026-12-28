//
//  Preferences.swift
//  R-Markdown
//
//  UI 偏好（持久化，v2 第一批）：字体缩放、三栏显隐、主题外观。
//  @Observable，注入 SwiftUI 环境；菜单命令 / 工具栏统一读写。
//  持久化用 UserDefaults：启动读、变更即写。
//

import AppKit
import SwiftUI

/// 三栏统一字号基准。编辑 / 大纲栏（pt）与预览 rem 基准（px）均基于此，默认不小于该值。
enum Typography {
    /// 编辑 / 大纲栏基准字号（pt）。
    static let baseSize: CGFloat = 18
    /// 预览栏 rem 基准字号（px；1pt≈1.33px，18px≈13.5pt）。
    static let previewBasePx: Double = 18
    /// 标题栏(chrome)字号（pt，不随 fontScale 缩放）。
    static let chromeSize: CGFloat = 18
}

/// 布局尺寸常量（避免散落硬编码像素，统一收口）。
enum Layout {
    /// 分隔条 hover 光晕宽度。
    static let dividerGlowWidth: CGFloat = 5
    /// 分隔条 hover 光晕透明度。
    static let dividerGlowAlpha: Double = 0.18
    /// 大纲行水平内边距。
    static let outlineRowPaddingH: CGFloat = 8
    /// 大纲行垂直内边距。
    static let outlineRowPaddingV: CGFloat = 3
    /// 大纲行圆角。
    static let outlineRowCornerRadius: CGFloat = 4
    /// 标题栏文件名脏标记圆点尺寸。
    static let titlebarDotSize: CGFloat = 6
    /// 标题栏文件名与脏标记圆点间距。
    static let titlebarDotSpacing: CGFloat = 4
    /// 标题栏文件名胶囊水平内边距（让文字在胶囊内留白）。
    static let titlebarNamePadding: CGFloat = 8
    // MARK: 三栏宽度（PaneSplitView；预览始终弹性填满）
    /// 大纲栏默认宽度。
    static let outlineDefaultWidth: CGFloat = 200
    /// 编辑栏默认宽度。
    static let editorDefaultWidth: CGFloat = 450
    /// 大纲栏可拖拽范围。
    static let outlineMinWidth: CGFloat = 140
    static let outlineMaxWidth: CGFloat = 420
    /// 编辑 / 预览栏可拖拽范围。
    static let paneMinWidth: CGFloat = 200
    static let paneMaxWidth: CGFloat = 900
    /// 分隔条命中区宽度。
    static let dividerHitWidth: CGFloat = 8
    // MARK: 空状态插画（EmptyStateArtwork）
    /// 空状态『文档』拟物插画：前景纸宽度（pt）。整体随此值等比缩放。
    static let emptyStateArtWidth: CGFloat = 176
    /// 空状态插画纸张倾斜角度（°）。
    static let emptyStateArtRotation: Double = 3.5
    /// 空状态插画投影模糊半径。
    static let emptyStateShadowRadius: CGFloat = 18
    /// 空状态插画投影 Y 偏移。
    static let emptyStateShadowY: CGFloat = 12
    // MARK: 统一搜索栏（v1.4）
    /// 搜索栏水平 / 垂直内边距。
    static let searchBarPaddingH: CGFloat = 12
    static let searchBarPaddingV: CGFloat = 6
    /// 跳转时把当前匹配放在视口高度的这个比例处（编辑 / 预览两栏一致；0.5 = 正中）。
    static let searchRevealFraction: CGFloat = 0.33
}

/// 通用间距常量。
enum Spacing {
    /// 默认 VStack 间距。
    static let defaultStack: CGFloat = 12
    /// 空状态插画与引导文字的间距（比默认留白更大，让插画透气）。
    static let emptyStateStack: CGFloat = 28
    /// 搜索栏内各控件间距。
    static let searchBarItems: CGFloat = 8
}

/// 大纲选中 / hover 态透明度。
enum OutlineTint {
    /// 选中态强调色透明度。
    static let selectedAlpha: Double = 0.12
    /// hover 态背景透明度。
    static let hoverAlpha: Double = 0.45
}

/// 编辑栏搜索高亮（系统查找高亮色 findHighlightColor 之上的透明度；预览栏颜色见 styles.css --search-*）。
enum SearchTint {
    /// 全部匹配的底色透明度。
    static let matchAlpha: Double = 0.35
    /// 当前匹配的底色透明度。
    static let currentAlpha: Double = 1.0
    /// 当前匹配的文字色（高亮黄底上，深色模式的浅色文字看不清）。
    static let currentForeground: NSColor = .black
}

/// 空状态插画各层透明度（叠加在语义色之上，浅 / 深主题自动适配）。
enum EmptyStateTint {
    /// 背景错落纸透明度（露出的一角，弱化避免抢戏）。
    static let leafAlpha: Double = 0.5
    /// 投影透明度（用 .primary：浅色为黑影、深色为白影，双向可见）。
    static let shadowAlpha: Double = 0.12
    /// H1 标题色条（强调色）透明度。
    static let headingAlpha: Double = 0.85
    /// 正文横线透明度。
    static let textLineAlpha: Double = 0.28
    /// 代码块背景透明度。
    static let codeBgAlpha: Double = 0.12
    /// 代码行透明度。
    static let codeLineAlpha: Double = 0.40
    /// 列表圆点（强调色）透明度。
    static let bulletAlpha: Double = 0.70
}

/// 外观模式：浅色 / 深色 / 跟随系统。
enum AppearanceMode: String, CaseIterable, Sendable {
    case system
    case light
    case dark

    var label: String {
        switch self {
        case .system: String(localized: "System")
        case .light: String(localized: "Light")
        case .dark: String(localized: "Dark")
        }
    }

    var systemImage: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }

    /// 对应 NSAppearance（system → nil 表示跟随系统全局设置）。
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

/// 三栏显隐。每窗口一份（ContentView 的 @SceneStorage，随窗口状态恢复）；
/// Preferences 只记最后一次的设置，作为新窗口的初始值。
struct PaneVisibility: Equatable {
    enum Pane { case outline, editor, preview }

    var outline = true
    var editor = true
    var preview = true

    subscript(pane: Pane) -> Bool {
        switch pane {
        case .outline: outline
        case .editor: editor
        case .preview: preview
        }
    }

    /// 切换一栏（编辑 / 预览至少其一常驻）。
    mutating func toggle(_ pane: Pane) {
        switch pane {
        case .outline: outline.toggle()
        case .editor: if !editor || preview { editor.toggle() }
        case .preview: if !preview || editor { preview.toggle() }
        }
    }

    init(outline: Bool = true, editor: Bool = true, preview: Bool = true) {
        self.outline = outline
        self.editor = editor
        self.preview = preview
    }

    /// @SceneStorage 用的字符串形式（"110" = 大纲、编辑开，预览关）；空串 / 非法返回 nil。
    init?(storage: String) {
        let flags = storage.map { $0 == "1" }
        guard storage.count == 3, storage.allSatisfy({ $0 == "0" || $0 == "1" }),
              flags[1] || flags[2] else { return nil }
        self.init(outline: flags[0], editor: flags[1], preview: flags[2])
    }

    var storage: String {
        [outline, editor, preview].map { $0 ? "1" : "0" }.joined()
    }
}

@Observable
final class Preferences {

    // MARK: 字体缩放

    /// 全局字号系数：1.0 = 基准。三栏统一 × scale。
    var fontScale: Double {
        didSet { defaults.set(fontScale, forKey: Key.fontScale) }
    }

    // MARK: 三栏显隐（新窗口的初始值；各窗口自己的状态在 ContentView）

    var panes: PaneVisibility {
        didSet {
            defaults.set(panes.outline, forKey: Key.showOutline)
            defaults.set(panes.editor, forKey: Key.showEditor)
            defaults.set(panes.preview, forKey: Key.showPreview)
        }
    }

    // MARK: 主题

    var appearance: AppearanceMode {
        didSet {
            defaults.set(appearance.rawValue, forKey: Key.appearance)
            applyAppearance()
        }
    }

    // MARK: 最近文件

    /// 最近打开的文件路径（最近在前，上限 recentLimit）。
    var recentFiles: [String] {
        didSet { defaults.set(recentFiles, forKey: Key.recentFiles) }
    }

    // MARK: 初始化（从 UserDefaults 读，绕过 didSet）

    init() {
        let d = UserDefaults.standard
        fontScale = Self.clamped(d.object(forKey: Key.fontScale) as? Double ?? 1.0)
        panes = PaneVisibility(
            outline: d.object(forKey: Key.showOutline) as? Bool ?? true,
            editor: d.object(forKey: Key.showEditor) as? Bool ?? true,
            preview: d.object(forKey: Key.showPreview) as? Bool ?? true
        )
        appearance = (d.string(forKey: Key.appearance).flatMap(AppearanceMode.init(rawValue:))) ?? .system
        recentFiles = d.stringArray(forKey: Key.recentFiles) ?? []
        applyAppearance()
    }

    // MARK: 字体缩放操作（⌘+ / ⌘- / ⌘0）

    func zoomIn() { fontScale = min(fontScale + Self.step, Self.maxScale) }
    func zoomOut() { fontScale = max(fontScale - Self.step, Self.minScale) }
    func resetZoom() { fontScale = 1.0 }

    /// 应用主题到整个 App（NSApp.appearance 传播到所有窗口与 WKWebView）。
    /// App 启动早期 NSApp 可能尚未创建（App.main() 内才初始化），此时跳过，
    /// 由 ContentView.onAppear 在 NSApp 就绪后补调一次以恢复持久化主题。
    func applyAppearance() {
        guard let app = NSApp else { return }
        app.appearance = appearance.nsAppearance
    }

    // MARK: 最近文件操作

    /// 记录一次打开：去重后置顶，截断到上限。
    func addRecent(_ url: URL) {
        let path = url.standardizedFileURL.path
        recentFiles.removeAll { $0 == path }
        recentFiles.insert(path, at: 0)
        if recentFiles.count > Self.recentLimit {
            recentFiles = Array(recentFiles.prefix(Self.recentLimit))
        }
    }

    /// 移除指定路径（文件失效时清理僵尸项）。
    func removeRecent(_ path: String) {
        recentFiles.removeAll { $0 == path }
    }

    // MARK: 常量

    private var defaults: UserDefaults { .standard }

    private enum Key {
        static let fontScale = "pref.fontScale"
        static let showOutline = "pref.showOutline"
        static let showEditor = "pref.showEditor"
        static let showPreview = "pref.showPreview"
        static let appearance = "pref.appearance"
        static let recentFiles = "pref.recentFiles"
    }

    /// 最近文件列表上限。
    static let recentLimit = 10

    static let minScale: Double = 0.7
    static let maxScale: Double = 2.0
    private static let step: Double = 0.1

    private static func clamped(_ value: Double) -> Double {
        min(max(value, minScale), maxScale)
    }
}

//
//  R_MarkdownApp.swift
//  R-Markdown
//
//  @main 入口：多窗口（一文件一窗口）、菜单命令、文件类型关联打开。
//  v3 变更：AppModel 下沉到每窗口（ContentView @State），本层只保留全局 Preferences；
//           双击 .md → openWindow 新窗口；⌘O / 最近文件 / 拖拽 → 当前窗口替换；
//           ⌘N 新空白窗口；⌘W / 红点 / ⌘Q 关闭前脏确认；菜单命令经 FocusedValue
//           定位 key window 的 model；查找替换接系统 find bar（FindCommands）。
//  v1.4：⌘F / ⌘G / ⇧⌘G / ⌘E 改走统一搜索栏（SearchController）；⌥⌘F 仍是系统替换条。
//

import AppKit
import SwiftUI

@main
struct R_MarkdownApp: App {

    @State private var preferences = Preferences()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// 空白窗口 scene id（⌘N 新建；文件窗口走 for: URL 组）。
    static let blankWindowID = "blank"

    var body: some Scene {
        // 文件窗口：窗口值即文件 URL，供 openWindow(value:) 打开新窗口与系统状态恢复
        WindowGroup(for: URL.self) { $url in
            ContentView(windowURL: $url)
                .environment(preferences)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                NewWindowCommand()
            }
            CommandGroup(after: .newItem) {
                FileCommands()
            }
            // macOS 的 CommandGroupPlacement 无 .find 组：挂在 Edit 菜单 Paste 组后
            //（系统 Find 的惯常位置），触发时沿响应链发给编辑栏
            CommandGroup(after: .pasteboard) {
                FindCommands()
            }
            CommandMenu("Open Recent") {
                RecentFilesCommands(preferences: preferences)
            }
            // 并进系统「显示」菜单（单独 CommandMenu 会多出第二个同名菜单）
            CommandGroup(after: .toolbar) {
                ZoomCommands(preferences: preferences)
            }
        }
        // 空白窗口：⌘N 新建，可立即编辑，⌘S 时弹保存面板命名
        WindowGroup(id: Self.blankWindowID) {
            ContentView()
                .environment(preferences)
        }
    }
}

// MARK: - FocusedValue：菜单命令定位 key window 的 AppModel

/// 多窗口下每窗一份 model，菜单命令（⌘O / ⌘S / ⌘W）只作用于当前 key window。
private struct AppModelKey: FocusedValueKey {
    typealias Value = AppModel
}

/// 统一搜索：菜单命令作用于 key window 的 SearchController。
private struct SearchControllerKey: FocusedValueKey {
    typealias Value = SearchController
}

extension FocusedValues {
    var appModel: AppModel? {
        get { self[AppModelKey.self] }
        set { self[AppModelKey.self] = newValue }
    }

    var searchController: SearchController? {
        get { self[SearchControllerKey.self] }
        set { self[SearchControllerKey.self] = newValue }
    }
}

// MARK: - 菜单命令

/// ⌘N：新空白窗口（TextEdit 式，命名延迟到 ⌘S）。
private struct NewWindowCommand: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("New Window") { openWindow(id: R_MarkdownApp.blankWindowID) }
            .keyboardShortcut("n")
    }
}

/// ⌘O / ⌘S / ⌘W：作用于当前 key window 的文档。
private struct FileCommands: View {
    @FocusedValue(\.appModel) private var appModel

    var body: some View {
        Button("Open…") { appModel?.showOpenPanel() }
            .keyboardShortcut("o")
            .disabled(appModel == nil)
        Divider()
        Button("Save") { appModel?.save() }
            .keyboardShortcut("s")
            .disabled(appModel == nil)
        Divider()
        Button("Close Window") { closeKeyWindow() }
            .keyboardShortcut("w")
            .disabled(appModel == nil)
    }

    private func closeKeyWindow() {
        guard let appModel, let window = WindowRegistry.window(for: appModel) else { return }
        if appModel.requestClose() { window.close() }
    }
}

/// 查找：⌘F / ⌘G / ⇧⌘G / ⌘E 走窗口顶部统一搜索栏（焦点在任意栏都可用，两栏同时高亮）；
/// 替换（⌥⌘F）仍用系统 find bar，由 SearchController 把焦点交给编辑栏并带上搜索词。
private struct FindCommands: View {
    @FocusedValue(\.searchController) private var search

    var body: some View {
        Button("Find…") { search?.show() }
            .keyboardShortcut("f")
        Button("Find Next") { search?.next() }
            .keyboardShortcut("g")
        Button("Find Previous") { search?.previous() }
            .keyboardShortcut("g", modifiers: [.shift])
        Divider()
        Button("Replace…") { search?.showReplace() }
            .keyboardShortcut("f", modifiers: [.option, .command])
        Button("Use Selection for Find") { search?.useSelection() }
            .keyboardShortcut("e")
    }
}

/// NSTextFinder 命令分发：`sendAction(to: nil)` 沿响应链找到 first responder
/// （编辑栏 NSTextView 实现了 performTextFinderAction(_:)）。
enum FindBar {
    /// 携带 tag 的 sender：NSTextFinder 经 `sender.tag`（NSTextFinder.Action rawValue）分发。
    private final class Command: NSObject {
        @objc let tag: Int
        init(_ tag: Int) { self.tag = tag; super.init() }
    }

    static func perform(_ action: NSTextFinder.Action) {
        NSApp.sendAction(
            #selector(NSTextView.performTextFinderAction(_:)),
            to: nil,
            from: Command(action.rawValue)
        )
    }
}

/// 最近文件：点击在当前窗口替换（混合式策略）；无窗口则新窗口打开。
/// preferences 由 App 层传入——Commands 里的视图不在窗口内容的环境树中，
/// 不能用 @Environment(Preferences.self)。
private struct RecentFilesCommands: View {
    let preferences: Preferences
    @FocusedValue(\.appModel) private var appModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if preferences.recentFiles.isEmpty {
            Button("No Recent Files") {}
                .disabled(true)
        } else {
            ForEach(preferences.recentFiles, id: \.self) { path in
                Button(URL(fileURLWithPath: path).lastPathComponent) {
                    openRecent(path)
                }
            }
        }
    }

    /// 打开最近文件；文件已失效则从列表移除并提示。
    private func openRecent(_ path: String) {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else {
            preferences.removeRecent(path)
            appModel?.loadError = String(localized: "The file no longer exists: \(url.lastPathComponent)")
            return
        }
        if let appModel {
            appModel.open(url: url)
        } else {
            openWindow(value: url)
        }
    }
}

/// 字体缩放（⌘+ / ⌘- / ⌘0，三栏统一）。
private struct ZoomCommands: View {
    let preferences: Preferences

    var body: some View {
        Button("Zoom In") { preferences.zoomIn() }
            .keyboardShortcut("+", modifiers: .command)
        Button("Zoom Out") { preferences.zoomOut() }
            .keyboardShortcut("-", modifiers: .command)
        Button("Actual Size") { preferences.resetZoom() }
            .keyboardShortcut("0")
    }
}

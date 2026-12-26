//
//  WindowLifecycle.swift
//  R-Markdown
//
//  多窗口生命周期支撑：
//  - WindowRegistry：window ↔ AppModel 注册表（⌘W / ⌘Q / 关闭劫持共用）
//  - WindowCloseGuard：红点关闭劫持——脏确认后再关，绕开 SwiftUI 私有管理的
//    NSWindow.delegate（替换 delegate 会破坏状态恢复，不碰）
//  - AppDelegate：⌘Q 退出前逐窗口脏确认
//

import AppKit
import SwiftUI

// MARK: - 窗口注册表

/// window ↔ AppModel 映射：ContentView 的 WindowCloseGuard 注册，
/// 菜单命令（⌘W）与退出确认（⌘Q）反查。
enum WindowRegistry {

    /// key（NSWindow）弱引用：窗口销毁条目自动清除，不悬挂。
    private static let table = NSMapTable<NSWindow, AppModel>.weakToStrongObjects()

    static func register(_ window: NSWindow, model: AppModel) {
        table.setObject(model, forKey: window)
    }

    static func appModel(for window: NSWindow) -> AppModel? {
        table.object(forKey: window)
    }

    /// appModel 所属的可见窗口（⌘W 用；窗口数个位数，遍历开销可忽略）。
    /// 参数名与静态方法同名，闭包内经 `Self.` 显式调用消歧。
    static func window(for appModel: AppModel) -> NSWindow? {
        NSApp?.windows.first { $0.isVisible && Self.appModel(for: $0) === appModel }
    }

    /// 已显示该文件的可见窗口。空白窗口就地打开的文件，窗口值不是这个 URL，
    /// openWindow(value:) 的同值去重认不出它，打开前先查这里。
    static func window(showing url: URL) -> NSWindow? {
        let target = url.standardizedFileURL
        return NSApp?.windows.first {
            $0.isVisible && Self.appModel(for: $0)?.document.fileURL?.standardizedFileURL == target
        }
    }
}

// MARK: - 红点关闭劫持

/// 把窗口红点（closeButton）的 target/action 换成本协调器：关闭前先走
/// `AppModel.requestClose()` 脏确认；确认放行后直接 `window.close()`。
/// SwiftUI 可能在窗口生命周期中重置按钮 target，updateNSView 每次重新武装。
struct WindowCloseGuard: NSViewRepresentable {

    let appModel: AppModel

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { Self.arm(view, coordinator: context.coordinator) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { Self.arm(view, coordinator: context.coordinator) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(appModel: appModel) }

    /// 注册 window ↔ model，并劫持红点按钮（视图入窗后才有 window，异步等一拍）。
    private static func arm(_ view: NSView, coordinator: Coordinator) {
        guard let window = view.window else { return }
        WindowRegistry.register(window, model: coordinator.appModel)
        guard let close = window.standardWindowButton(.closeButton) else { return }
        close.target = coordinator
        close.action = #selector(Coordinator.closeClicked(_:))
    }

    final class Coordinator: NSObject {
        let appModel: AppModel
        init(appModel: AppModel) { self.appModel = appModel }

        @objc func closeClicked(_ sender: NSControl) {
            guard let window = sender.window else { return }
            if appModel.requestClose() { window.close() }
        }
    }
}

// MARK: - 退出确认（⌘Q）

/// App 委托：退出前对所有脏窗口逐个弹「存储 / 不存储 / 取消」；任一取消即中止退出。
final class AppDelegate: NSObject, NSApplicationDelegate {

    /// 关掉系统自动标签页：「合并所有窗口」后标签上的 ✕ 不经红点按钮，会绕过关闭保护；
    /// 本 App 只做多窗口，不做标签页。
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let allResolved = resolveDirtyWindows()
        // terminateLater + 异步 reply：本轮 runModal 结束后再答复，避免重入
        DispatchQueue.main.async {
            sender.reply(toApplicationShouldTerminate: allResolved)
        }
        return .terminateLater
    }

    /// 逐窗口处理脏确认（NSAlert.runModal 允许串行弹窗）；全部放行返回 true。
    /// 只看可见窗口：选「不存储」的窗口关闭后文档仍是脏的，若 SwiftUI 还把它留在
    /// NSApp.windows 里，不过滤就会对它反复弹窗。
    private func resolveDirtyWindows() -> Bool {
        while let window = NSApp.windows.first(where: {
            $0.isVisible && WindowRegistry.appModel(for: $0)?.document.isDirty == true
        }) {
            guard let appModel = WindowRegistry.appModel(for: window), appModel.requestClose() else { return false }
            window.close()
        }
        return true
    }
}

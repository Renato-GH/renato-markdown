//
//  AppModel.swift
//  R-Markdown
//
//  窗口级状态：持有当前文档，处理打开 / 保存面板与文件加载。
//  v3 起每窗口一份（ContentView @State）；全局共享的只有 Preferences。
//  外部修改检测：ExternalChangeMonitor 轮询磁盘 mtime，发现外部改动触发重载或提示。
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

@Observable
final class AppModel {

    /// 当前打开的文档（本窗口的；多窗口互不共享）。
    var document = MarkdownDocument()

    /// 用户可见的错误提示（nil 表示无）。
    var loadError: String?

    // MARK: 外部修改检测

    /// 文件外部修改监视器（轮询磁盘 mtime）。
    private let externalMonitor = ExternalChangeMonitor()

    /// 外部改动待用户确认（弹提示）；true 时呈现"重新加载 / 保留修改"。
    var pendingExternalReload = false

    /// 外部改动提示正文。
    var pendingExternalReloadMessage = ""

    /// 文件被移动 / 删除 / 重载失败提示（非 nil 即弹"文件不可用"）。
    var externalFileError: String?

    // 生命周期：v3 起每窗口一份，窗口关闭随 scene 销毁。所有关闭路径（红点 / ⌘W / ⌘Q）
    // 都经 requestClose() 同步停止外部监视；deinit 异步兜底再停一次，保证轮询 Timer
    // 不随已关窗口泄漏（Timer 被 RunLoop 强引用，不会随 AppModel 释放而停止）。
    deinit {
        // default-isolation 模式下 deinit 是 nonisolated，不能同步调 MainActor 方法；
        // 经主队列异步停。闭包只捕获独立的 monitor（timer 强引用它，存活无忧），
        // 不捕获正在析构的 self。
        let monitor = externalMonitor
        Task { @MainActor in monitor.stop() }
    }

    // MARK: 文档操作

    /// 打开指定 URL 的文件（替换本窗口文档）。
    /// ⌘O / 最近文件 / 拖入都走这里：有未保存修改先确认，与关闭路径同一套保护。
    func open(url: URL) {
        guard resolveUnsavedChanges() else { return }
        do {
            try document.load(from: url)
            externalMonitor.start(url: url, owner: self)
        } catch {
            loadError = String(localized: "Couldn’t open “\(url.lastPathComponent)”: \(error.localizedDescription)")
        }
    }

    /// 弹出打开面板。
    func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = Self.markdownTypes
        panel.title = String(localized: "Open Markdown File")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        open(url: url)
    }

    /// 保存：原文件仍在则写回；从未保存或原文件已失联则弹另存面板。
    func save() {
        // 从未保存的新文档 → 弹保存面板。
        guard let url = document.fileURL else {
            saveAs(
                title: String(localized: "Save Markdown File"),
                message: "",
                suggestedName: document.displayName + ".md",
                directoryURL: nil
            )
            return
        }

        // 原文件已不在原位置（被 Finder 移动 / 删除）：不在原地静默复活文件，
        // 改走另存面板，默认指向原目录、原名，把"存回原位 / 换地方"的选择交给用户。
        // 外部检测靠 2s 轮询，"移动后赶在轮询前保存"会绕过它；这里在保存动作本身再校验一次，
        // 从根上堵住原地复活（旧 fileURL 不随 Finder 移动更新）。
        guard FileManager.default.fileExists(atPath: url.path) else {
            saveAs(
                title: String(localized: "Save Markdown File As"),
                message: String(localized: "“\(url.lastPathComponent)” was moved or deleted. Choose a new place to save it."),
                suggestedName: url.lastPathComponent,
                directoryURL: url.deletingLastPathComponent()
            )
            return
        }

        // 原文件在 2s 轮询窗口内被外部改写过：先确认，避免静默覆盖外部改动。
        // 与上面的存在性校验对称——检测绑在保存动作本身，不受轮询间隔影响。
        if let diskMtime = MarkdownDocument.modificationDate(of: url), isExternallyModified(diskMtime) {
            guard confirm(
                message: String(localized: "“\(url.lastPathComponent)” was changed by another app"),
                info: String(localized: "Saving now will overwrite those changes."),
                action: String(localized: "Overwrite")
            ) else { return }
        }

        // 原文件仍在：直接写回。
        write(to: url)
    }

    /// 写盘并按写入目标重建监视（另存后目标即新路径）。
    /// .atomic 写会换 inode，但轮询按路径读 mtime 不受影响；重建只为刷新 owner / 重置定时器。
    /// 原编码装不下新内容时问一次是否转 UTF-8，确认后只重写盘——保存前的存在性 / mtime 校验已过，不再重复弹窗。
    @discardableResult
    private func write(to url: URL) -> Bool {
        do {
            try document.save(to: url)
            externalMonitor.start(url: url, owner: self)
            return true
        } catch MarkdownDocumentError.unencodable(let encoding) {
            guard confirm(
                message: String(localized: "Can’t save using the “\(String.localizedName(of: encoding))” encoding"),
                info: String(localized: "This document contains characters that the encoding can’t represent. Converting to UTF-8 keeps all of them."),
                action: String(localized: "Convert to UTF-8 and Save")
            ) else { return false }
            document.convertToUTF8()
            return write(to: url)
        } catch {
            loadError = String(localized: "Couldn’t save the file: \(error.localizedDescription)")
            return false
        }
    }

    /// 二选一确认框（警告样式）：true = 用户点了 action 按钮。
    private func confirm(message: String, info: String, action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = info
        alert.alertStyle = .warning
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// 弹另存面板保存到用户选定路径，成功后切换监视目标。
    /// 用于从未保存的新文档，或原文件已失联（被移动 / 删除）的文档——后者需把选择权交还用户，
    /// 而非用旧 fileURL 静默重建。
    @discardableResult
    private func saveAs(title: String, message: String, suggestedName: String, directoryURL: URL?) -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = Self.markdownTypes
        panel.title = title
        panel.message = message
        panel.nameFieldStringValue = suggestedName
        if let directoryURL {
            panel.directoryURL = directoryURL
        }
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        return write(to: url)
    }

    // MARK: 窗口关闭

    /// 关闭前确认：通过后停止外部监视。
    /// - Returns: true = 可以关闭（已保存或用户选择放弃）；false = 取消关闭。
    @discardableResult
    func requestClose() -> Bool {
        guard resolveUnsavedChanges() else { return false }
        externalMonitor.stop()
        return true
    }

    /// 丢弃当前文档前的确认（关闭 / 替换共用）：干净直接放行；有未保存修改弹「存储 / 不存储 / 取消」。
    /// 存储走 `save()`（未命名 / 文件失联时内部弹另存面板，取消即保存失败）。
    /// 不动外部监视：关闭由调用方停，替换由 open 重建；替换失败时旧文档的监视保持原样。
    /// - Returns: true = 可以继续（已保存或用户选择放弃）；false = 取消。
    private func resolveUnsavedChanges() -> Bool {
        guard document.isDirty else { return true }

        let alert = NSAlert()
        alert.messageText = String(localized: "Do you want to save the changes you made to “\(document.displayName)”?")
        alert.informativeText = String(localized: "Your changes will be lost if you don’t save them.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: String(localized: "unsavedChanges.save", defaultValue: "Save"))
        alert.addButton(withTitle: String(localized: "Don’t Save"))
        alert.addButton(withTitle: String(localized: "Cancel"))

        switch alert.runModal() {
        case .alertFirstButtonReturn: // 存储：保存成功（isDirty 归零）才放行
            save()
            return !document.isDirty
        case .alertSecondButtonReturn: // 不存储：直接丢弃
            return true
        default: // 取消
            return false
        }
    }

    // MARK: 外部修改处理

    /// mtime 比对阈值（秒）：差值小于此视为同一写入，忽略。
    /// APFS 修改时间有亚秒精度，0.001 足以分辨真实的外部写入与自身 save。
    private static let externalChangeGrace: TimeInterval = 0.001

    /// 轮询回调（主线程）：比对磁盘 mtime 与上次记录值，判定是否外部改动。
    /// 仅由 ExternalChangeMonitor 的 Timer 在主 RunLoop 调用。
    func checkExternalChange() {
        guard let url = document.fileURL else { return }

        guard let diskMtime = MarkdownDocument.modificationDate(of: url) else {
            // 文件已不存在（被移动 / 删除）
            externalMonitor.stop()
            externalFileError = String(localized: "“\(url.lastPathComponent)” was moved or deleted.")
            return
        }

        guard isExternallyModified(diskMtime) else { return }

        if document.isDirty {
            // 有未保存修改：提示用户，避免静默丢失；暂停轮询防止反复弹窗。
            pendingExternalReloadMessage = String(localized: "“\(url.lastPathComponent)” was changed by another app. Reloading will discard your unsaved changes.")
            pendingExternalReload = true
            externalMonitor.stop()
        } else {
            // 干净状态：静默重载（参考 VS Code 行为）。
            reloadFromDisk(url: url)
        }
    }

    /// 磁盘 mtime 与上次读 / 写记录值不同 → 外部改动。
    /// save / load 后记录值即写盘时刻，自身写入（相等）被忽略；用「不等」而非「更新」，
    /// `cp -p` / 备份恢复这类带回旧 mtime 的写入也算。
    private func isExternallyModified(_ diskMtime: Date) -> Bool {
        guard let recorded = document.fileModificationDate else { return true }
        return abs(diskMtime.timeIntervalSince(recorded)) > Self.externalChangeGrace
    }

    /// 重载磁盘内容到当前文档（保留原 fileURL，刷新 text / mtime / 编码快照）。
    func reloadFromDisk(url: URL) {
        do {
            try document.load(from: url)
        } catch {
            externalFileError = String(localized: "Couldn’t reload “\(url.lastPathComponent)”: \(error.localizedDescription)")
        }
    }

    /// 用户确认：丢弃当前编辑，重载磁盘版本，恢复监视。
    func confirmExternalReload() {
        guard let url = document.fileURL else { return }
        pendingExternalReload = false
        reloadFromDisk(url: url)
        externalMonitor.start(url: url, owner: self)
    }

    /// 用户拒绝：保留当前编辑，暂停监视直至下次保存或手动重载。
    func dismissExternalReload() {
        pendingExternalReload = false
        externalMonitor.stop()
    }

    // MARK: 文件类型

    /// 接受的 Markdown 类型：.md / .markdown / 纯文本兜底。
    static let markdownTypes: [UTType] = {
        var types: [UTType] = []
        if let md = UTType(filenameExtension: "md") { types.append(md) }
        if let markdown = UTType(filenameExtension: "markdown") { types.append(markdown) }
        types.append(.plainText)
        return types
    }()

    /// URL 是否为可接受的 Markdown 文件。
    /// nonisolated：纯函数（仅判扩展名），不访问实例状态，任意 actor / 闭包上下文可调用。
    nonisolated static func isMarkdown(_ url: URL) -> Bool {
        ["md", "markdown"].contains(url.pathExtension.lowercased())
    }
}

// MARK: - ExternalChangeMonitor

/// 文件外部修改监视器：主线程 Timer 轮询磁盘 mtime。
///
/// 设计选择（轮询而非 DispatchSource）：
/// - 单文件个人小工具，2s 轮询开销可忽略；
/// - 免 `DispatchSource` 在 Swift 6 严格并发下的 Sendable 跨界复杂度；
/// - 免 `.atomic` 写盘（临时文件 + rename）更换 inode 导致监听失效的坑——轮询按路径读不受影响。
///
/// 用 `Timer(target:selector:)` 而非 block 闭包，避免捕获非 Sendable 的 owner；
/// tick 始终在主 RunLoop 执行，全程无并发隔离问题。
/// `@unchecked Sendable`：全部状态（owner / timer）只在主线程触碰，跨隔离传递
/// （如 AppModel deinit 的兜底停止）不构成数据竞争。
final class ExternalChangeMonitor: NSObject, @unchecked Sendable {

    /// 轮询间隔（秒）：单文件场景下 2s 在及时性与开销间的折中。
    static let interval: TimeInterval = 2

    private weak var owner: AppModel?
    private var timer: Timer?

    /// 开始监视指定 URL（替换之前的监视目标）。
    func start(url: URL, owner: AppModel) {
        self.owner = owner
        timer?.invalidate()
        let t = Timer(timeInterval: Self.interval, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        // common mode：编辑 / 滚动（trackball 拖拽）期间也持续轮询，不被主 RunLoop 切换挂起。
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// 停止监视。
    func stop() {
        timer?.invalidate()
        timer = nil
        owner = nil
    }

    @objc private func tick() {
        owner?.checkExternalChange()
    }
}

//
//  EditorTextView.swift
//  R-Markdown
//
//  NSViewRepresentable 包裹 NSTextView：系统默认字体、纯文本编辑栏。
//  双向绑定到 document.text；关闭自动引号 / 破折号替换以免破坏 Markdown 符号。
//  点击大纲跳转定位行。
//  滚动监听 → 回调可见首行（节流 ~50ms），驱动预览单向同步。
//  v2：字号缩放（fontScale 与大纲 / 预览统一）。
//  v3：字体改系统默认（systemFont）。原 SF Mono 等宽对 CJK 共享码位标点（弯引号等）
//      自带半角窄拉丁字形，中文标点显示成英文样；系统默认字体遇到这些码位会经
//      .CJKSymbolsFallback 机制回退为中文全角字形（备忘录等其他 app 同源），
//      跟随系统字体设置，无需任何特设路由（v3 之前的码位路由代码已删除）。
//  v1.4：统一搜索——temporary attributes 高亮全部匹配，跳转时光标移到当前项并滚到视口上部。
//

import AppKit
import SwiftUI
import QuartzCore

struct EditorTextView: NSViewRepresentable {

    @Binding var text: String

    /// 点击大纲跳转请求（变化时滚动并定位光标）。
    var outlineJump: OutlineJump? = nil

    /// 预览滚动驱动的编辑同步行号（双向同步 预览→编辑）。
    var previewScrollLine: Int? = nil

    /// 字号缩放系数（与大纲 / 预览统一，1.0 = 基准）。
    var fontScale: Double = 1.0

    /// 编辑栏滚动回调（传可见首行行号，驱动预览同步）。
    var onEditorScroll: ((Int) -> Void)? = nil

    /// 统一搜索：登记 NSTextView（⌘E 取选区、⌥⌘F 交焦点）。
    var search: SearchController? = nil

    /// 统一搜索高亮快照。
    var searchHighlight: SearchHighlight = .none

    /// 字号：系统基准 × scale，下限保证可读。
    private static let minReadableSize: CGFloat = 8
    private var editorFontSize: CGFloat {
        max(Typography.baseSize * CGFloat(fontScale), Self.minReadableSize)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = NSTextView()

        // 纯文本、系统默认字体（CJK 标点经系统回退渲染为中文全角字形）
        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = .systemFont(ofSize: editorFontSize)

        // 系统语义色（不硬编码颜色）
        textView.textColor = .labelColor
        textView.backgroundColor = .textBackgroundColor
        textView.insertionPointColor = .labelColor

        // 关闭会破坏 Markdown 源码的自动替换
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.smartInsertDeleteEnabled = false

        // 系统查找条（v1.4 起只用于 ⌥⌘F 替换，查找走统一搜索栏）：NSTextView 只实现命令响应，
        // 需开 find bar + 把命令发进响应链（SearchController.showReplace → FindBar）才能生效
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true

        // 文本随宽度换行、垂直无限延伸
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.size = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 8, height: 8)

        textView.delegate = context.coordinator
        textView.string = text

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = false
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        scrollView.documentView = textView
        context.coordinator.attach(scrollView)
        search?.editor = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? NSTextView else { return }
        // 仅当外部（如打开新文件）内容不同时同步，避免编辑时光标跳动。
        // 输入法组字中（拼音未上屏）不同步：组字文字已在 textView 里，但不发 textDidChange，
        // binding 仍是旧值；此时任何一次视图刷新（防抖渲染、滚动同步）都会整体替换文本，
        // 吞掉组字并把光标甩到文末。
        if !textView.hasMarkedText(), textView.string != text {
            textView.string = text
            // 整体替换（打开 / 重载 / 新建）后旧 undo 记录的 range 已失效，
            // 留着会让 ⌘Z 把上一份文档的编辑撤进新内容。
            textView.undoManager?.removeAllActions()
        }
        // 点击大纲跳转（程序化滚动，抑制 onEditorScroll 防回环）
        if let jump = outlineJump, context.coordinator.lastOutlineJump != jump {
            context.coordinator.lastOutlineJump = jump
            context.coordinator.scrollProgrammatically { scrollToLine(jump.line, in: textView) }
        }
        // 预览滚动驱动编辑（程序化，抑制回环；只滚动不改光标）
        if let line = previewScrollLine, context.coordinator.lastPreviewLine != line {
            context.coordinator.lastPreviewLine = line
            context.coordinator.scrollProgrammatically { scrollToLine(line, in: textView, select: false) }
        }
        // 字号缩放（外部 fontScale 变化时更新）
        if textView.font?.pointSize != editorFontSize {
            textView.font = .systemFont(ofSize: editorFontSize)
        }
        search?.editor = textView
        applySearchHighlight(in: textView, coordinator: context.coordinator)
    }

    // MARK: 统一搜索

    /// 重画搜索高亮（版本变化时）；跳转序号变化时选中当前项并滚到视口上部（程序化，不反向驱动预览）。
    private func applySearchHighlight(in textView: NSTextView, coordinator: Coordinator) {
        let highlight = searchHighlight
        guard highlight.version != coordinator.appliedSearchVersion,
              let lm = textView.layoutManager else { return }
        coordinator.appliedSearchVersion = highlight.version
        let length = (textView.string as NSString).length
        let full = NSRange(location: 0, length: length)
        lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: full)
        lm.removeTemporaryAttribute(.foregroundColor, forCharacterRange: full)
        // 匹配基于的源码与视图不同步（极短的切换间隙）时越界的 range 跳过，下个版本会重画
        let valid = { (r: NSRange) in NSMaxRange(r) <= length }
        let matchColor = NSColor.findHighlightColor.withAlphaComponent(SearchTint.matchAlpha)
        for match in highlight.matches where valid(match.range) {
            lm.addTemporaryAttribute(.backgroundColor, value: matchColor, forCharacterRange: match.range)
        }
        guard let index = highlight.current, highlight.matches.indices.contains(index) else { return }
        let current = highlight.matches[index].range
        guard valid(current) else { return }
        lm.addTemporaryAttributes([
            .backgroundColor: NSColor.findHighlightColor.withAlphaComponent(SearchTint.currentAlpha),
            .foregroundColor: SearchTint.currentForeground,
        ], forCharacterRange: current)
        if highlight.revealSerial != coordinator.appliedSearchReveal {
            coordinator.appliedSearchReveal = highlight.revealSerial
            // 只把光标移到匹配处、不选中：编辑栏没焦点时选区是灰色，会盖住当前项的高亮
            textView.setSelectedRange(NSRange(location: current.location, length: 0))
            coordinator.scrollProgrammatically { reveal(current, in: textView) }
        }
    }

    /// 把 range 滚到视口高度的 searchRevealFraction 处（已在视口中部区域内则不动，免得连按 ⌘G 时画面乱跳）。
    private func reveal(_ range: NSRange, in textView: NSTextView) {
        guard let lm = textView.layoutManager, let tc = textView.textContainer,
              let clip = textView.enclosingScrollView?.contentView as? NSClipView else {
            textView.scrollRangeToVisible(range)
            return
        }
        let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let rect = lm.boundingRect(forGlyphRange: glyphs, in: tc)
            .offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
        let visible = clip.bounds
        let comfort = visible.insetBy(dx: 0, dy: visible.height * Layout.searchRevealFraction / 2)
        if comfort.contains(CGPoint(x: comfort.midX, y: rect.midY)) { return }
        let maxY = max(0, textView.frame.height - visible.height)
        let y = min(max(0, rect.minY - visible.height * Layout.searchRevealFraction), maxY)
        clip.scroll(to: CGPoint(x: visible.origin.x, y: y))
        textView.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    /// 滚动到第 line 行（NSString 查找换行符，UTF-16 安全），并强制该行贴顶。
    /// - Parameter select: 大纲点击需定位光标（true）；预览驱动的同步只滚动不改光标（false）。
    private func scrollToLine(_ target: Int, in textView: NSTextView, select: Bool = true) {
        let nsText = textView.string as NSString
        let length = nsText.length
        var line = 1
        var loc = 0
        var lineStart = 0
        while line < target && loc < length {
            let r = nsText.range(of: "\n", range: NSRange(location: loc, length: length - loc))
            if r.location == NSNotFound { lineStart = length; break }
            lineStart = r.location + 1
            loc = lineStart
            line += 1
        }
        let location = min(lineStart, length)
        if select { textView.setSelectedRange(NSRange(location: location, length: 0)) }
        // 贴顶定位（见 scrollLineToTop）：与预览 scrollIntoView({block:'start'}) 对称。
        scrollLineToTop(characterLocation: location, in: textView)
    }

    /// 把指定字符位置所在行滚到编辑栏视口顶部（贴顶）。
    ///
    /// 为何不用 `scrollRangeToVisible`：它只在目标不可见时做最小滚动，目标常落在视口中下部，
    /// 导致「预览→编辑」与「编辑→预览」的 `scrollIntoView({block:'start'})` 不对称——预览把第 N
    /// 行贴到顶，编辑却只让第 N 行"可见"，两栏对不齐。这里改为强制贴顶，使两方向定位语义一致。
    /// 仍包在 `scrollProgrammatically` 内，由 `isProgrammaticScroll` 抑制回环。
    private func scrollLineToTop(characterLocation location: Int, in textView: NSTextView) {
        guard let lm = textView.layoutManager,
              let tc = textView.textContainer,
              let clip = textView.enclosingScrollView?.contentView as? NSClipView else {
            textView.scrollRangeToVisible(NSRange(location: location, length: 0))
            return
        }
        let glyphRange = lm.glyphRange(forCharacterRange: NSRange(location: location, length: 0), actualCharacterRange: nil)
        let lineRect = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
        // boundingRect 在 textContainer 坐标系；+ textContainerOrigin 转 textView 坐标，才是 clipView
        // origin 语义。让行顶贴 clip 顶（与 block:'start' 一致）；clamp ≥ 0 防文档顶部越界。
        let origin = CGPoint(x: clip.bounds.origin.x, y: max(0, lineRect.minY + textView.textContainerOrigin.y))
        clip.scroll(to: origin)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    // MARK: Coordinator

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: EditorTextView
        var lastOutlineJump: OutlineJump? = nil
        var lastPreviewLine: Int? = nil
        var appliedSearchVersion = -1
        var appliedSearchReveal = 0
        private weak var scrollView: NSScrollView?
        private weak var textView: NSTextView?
        private var lastNotify: CFTimeInterval = 0
        /// 程序化滚动标志：期间抑制 onEditorScroll，防止 预览→编辑→预览 回环。
        private var isProgrammaticScroll = false

        init(_ parent: EditorTextView) { self.parent = parent }

        func attach(_ scrollView: NSScrollView) {
            self.scrollView = scrollView
            self.textView = scrollView.documentView as? NSTextView
            NotificationCenter.default.addObserver(
                self, selector: #selector(scrollViewDidScroll),
                name: NSView.boundsDidChangeNotification, object: scrollView.contentView
            )
        }

        deinit { NotificationCenter.default.removeObserver(self) }

        /// 程序化滚动：置标志执行 block，短窗口后清除（覆盖 scroll 事件传播）。
        func scrollProgrammatically(_ block: () -> Void) {
            isProgrammaticScroll = true
            block()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                self?.isProgrammaticScroll = false
            }
        }

        @objc func scrollViewDidScroll() {
            guard let scrollView, let textView else { return }
            // 程序化滚动（预览驱动 / 大纲点击）触发的滚动事件不反向驱动，防回环
            if isProgrammaticScroll { return }
            // 节流 ~50ms，避免滚动高频触发预览更新
            let now = CACurrentMediaTime()
            if now - lastNotify < 0.05 { return }
            lastNotify = now
            parent.onEditorScroll?(firstVisibleLine(textView: textView, scrollView: scrollView))
        }

        /// 可见区域最顶部对应的首行号（1-based）。
        private func firstVisibleLine(textView: NSTextView, scrollView: NSScrollView) -> Int {
            guard let lm = textView.layoutManager, let tc = textView.textContainer else { return 1 }
            let rect = scrollView.contentView.visibleRect
            guard rect.height > 0 else { return 1 }
            let point = CGPoint(x: 0, y: rect.minY + 1)
            let glyphIndex = lm.glyphIndex(for: point, in: tc)
            let charIndex = max(lm.characterIndexForGlyph(at: glyphIndex), 0)
            let nsText = textView.string as NSString
            let safe = min(charIndex, nsText.length)
            // 行号 = 该字符之前的换行数 + 1
            return nsText.substring(to: safe).filter { $0 == "\n" }.count + 1
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = notification.object as? NSTextView else { return }
            parent.text = tv.string
        }
    }
}

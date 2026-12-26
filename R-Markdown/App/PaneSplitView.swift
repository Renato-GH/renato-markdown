//
//  PaneSplitView.swift
//  R-Markdown
//
//  v2：自建可拖拽三栏分隔布局，替代 HSplitView 默认细条。
//  - 分隔条为 AppKit NSView：cursorRect + trackingArea 提供可靠的 ↔ 光标、hover 高亮、拖拽
//    （SwiftUI onHover / NSCursor.push 在跨 NSTextView·WKWebView 邻居时不可靠，故用 AppKit 原生）
//  - 显隐：仅渲染可见列；最后可见列弹性填满，其余用各自存储宽度
//  - 颜色用系统语义色（separatorColor / controlAccentColor），不硬编码
//

import AppKit
import SwiftUI

struct PaneSplitView<Outline: View, Editor: View, Preview: View>: View {

    let showOutline: Bool
    let showEditor: Bool
    let showPreview: Bool

    @ViewBuilder let outline: () -> Outline
    @ViewBuilder let editor: () -> Editor
    @ViewBuilder let preview: () -> Preview

    /// 大纲 / 编辑栏存储宽度（预览始终弹性填满，无需存储）。
    @State private var outlineWidth: CGFloat = Layout.outlineDefaultWidth
    @State private var editorWidth: CGFloat = Layout.editorDefaultWidth

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                // 以栏种类为 id（不用下标）：隐藏大纲后编辑栏下标从 1 变 0，按下标认身份会让
                // SwiftUI 重建 NSTextView / WKWebView，丢掉查找条、撤销栈、选区与滚动位置。
                ForEach(Array(kinds.enumerated()), id: \.element) { index, kind in
                    pane(kind)
                        .frame(width: paneWidth(kind, isLast: index == kinds.count - 1))
                        .frame(maxHeight: .infinity)

                    if index < kinds.count - 1 {
                        PaneDivider(
                            width: binding(for: kind),
                            minWidth: minWidth(for: kind),
                            maxWidth: maxWidth(for: kind)
                        )
                        .frame(maxHeight: .infinity)
                        .frame(width: Layout.dividerHitWidth)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
    }

    // MARK: 可见列

    private enum Kind { case outline, editor, preview }

    private var kinds: [Kind] {
        var result: [Kind] = []
        if showOutline { result.append(.outline) }
        if showEditor { result.append(.editor) }
        if showPreview { result.append(.preview) }
        return result
    }

    @ViewBuilder
    private func pane(_ kind: Kind) -> some View {
        switch kind {
        case .outline: outline()
        case .editor: editor()
        case .preview: preview()
        }
    }

    /// 最后可见列弹性（返回 nil）；其余返回各自存储宽度。
    private func paneWidth(_ kind: Kind, isLast: Bool) -> CGFloat? {
        guard !isLast else { return nil }
        switch kind {
        case .outline: return outlineWidth
        case .editor: return editorWidth
        case .preview: return nil
        }
    }

    // MARK: 分隔条绑定 / 宽度范围（preview 永居末，不作为分隔条左列）

    private func binding(for kind: Kind) -> Binding<CGFloat> {
        switch kind {
        case .outline: $outlineWidth
        case .editor: $editorWidth
        case .preview: .constant(0)
        }
    }

    private func minWidth(for kind: Kind) -> CGFloat {
        switch kind {
        case .outline: Layout.outlineMinWidth
        case .editor, .preview: Layout.paneMinWidth
        }
    }

    private func maxWidth(for kind: Kind) -> CGFloat {
        switch kind {
        case .outline: Layout.outlineMaxWidth
        case .editor, .preview: Layout.paneMaxWidth
        }
    }
}

/// 可拖拽分隔条（AppKit NSView）。
/// - `resetCursorRects` + `mouseEntered` 双重设置 ↔ 光标（系统级 / AppKit 原生，跨邻居可靠）
/// - hover 高亮系统强调色；`mouseDragged` 拖拽改相邻栏宽
private struct PaneDivider: NSViewRepresentable {

    let width: Binding<CGFloat>
    let minWidth: CGFloat
    let maxWidth: CGFloat

    func makeNSView(context: Context) -> DividerView { DividerView() }

    func updateNSView(_ nsView: DividerView, context: Context) {
        nsView.onDrag = { delta in
            width.wrappedValue = min(max(width.wrappedValue + delta, minWidth), maxWidth)
        }
    }

    final class DividerView: NSView {

        var onDrag: ((CGFloat) -> Void)?
        private var isHovering = false
        private var lastX: CGFloat = 0

        /// 视觉条宽度。
        private static let barWidth: CGFloat = 1

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach { removeTrackingArea($0) }
            addTrackingArea(NSTrackingArea(
                rect: bounds,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
                owner: self,
                userInfo: nil
            ))
        }

        /// 系统级光标：鼠标在本视图区域显示 ↔（声明式兜底）。
        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .resizeLeftRight)
        }

        override func draw(_ dirtyRect: NSRect) {
            // hover 时绘制更宽的半透明光晕条，让过渡视觉更柔和
            if isHovering {
                let glowColor = NSColor.controlAccentColor.withAlphaComponent(Layout.dividerGlowAlpha)
                glowColor.setFill()
                let glow = Layout.dividerGlowWidth
                NSRect(
                    x: (bounds.width - glow) / 2,
                    y: 0,
                    width: glow,
                    height: bounds.height
                ).fill()
            }

            // 视觉中心线
            let lineColor: NSColor = isHovering ? .controlAccentColor : .separatorColor
            lineColor.setFill()
            let w = Self.barWidth
            NSRect(x: (bounds.width - w) / 2, y: 0, width: w, height: bounds.height).fill()
        }

        override func mouseEntered(with event: NSEvent) {
            isHovering = true
            needsDisplay = true
            NSCursor.resizeLeftRight.set()
        }

        // 持续设 ↔：压住相邻 WKWebView 对光标的抢占（它内部会主动 reclaim 箭头光标）。
        override func mouseMoved(with event: NSEvent) {
            NSCursor.resizeLeftRight.set()
        }

        override func mouseExited(with event: NSEvent) {
            isHovering = false
            needsDisplay = true
            NSCursor.arrow.set()
        }

        override func mouseDown(with event: NSEvent) { lastX = event.locationInWindow.x }

        override func mouseDragged(with event: NSEvent) {
            let x = event.locationInWindow.x
            onDrag?(x - lastX)
            lastX = x
        }
    }
}

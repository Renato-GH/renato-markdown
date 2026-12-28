//
//  OutlineView.swift
//  R-Markdown
//
//  大纲栏：递归 DisclosureGroup 标题树，默认全部展开（叶子无三角，保留可折叠）。
//  点击触发跳转（onSelect 传行号）。
//  v2：字号缩放（fontScale 与编辑 / 预览统一，层级用相对系数 × scale）。
//

import AppKit
import SwiftUI

struct OutlineView: View {

    let items: [OutlineItem]

    /// 字号缩放系数（与编辑 / 预览统一）。
    var fontScale: Double = 1.0

    /// 当前选中行号（nil = 无选中）。
    var selectedLine: Int?

    let onSelect: (Int) -> Void

    var body: some View {
        List {
            ForEach(items) { item in
                OutlineRow(
                    item: item,
                    fontScale: fontScale,
                    selectedLine: selectedLine,
                    onSelect: onSelect
                )
            }
        }
        .listStyle(.sidebar)
    }
}

/// 单个大纲行：hover 与选中态有视觉反馈。
private struct OutlineRow: View {

    let item: OutlineItem
    let fontScale: Double
    /// 当前选中行号（nil = 无选中）。各级节点按自身 item.line 比对，避免父选中泄漏给子。
    let selectedLine: Int?
    let onSelect: (Int) -> Void

    @State private var isExpanded = true
    @State private var isHovered = false

    /// 该行是否选中：以自身行号比对（递归构造子节点时各自计算，不再下传父值）。
    private var isSelected: Bool { selectedLine == item.line }

    var body: some View {
        if let children = item.children, !children.isEmpty {
            DisclosureGroup(isExpanded: $isExpanded) {
                ForEach(children) { child in
                    OutlineRow(
                        item: child,
                        fontScale: fontScale,
                        selectedLine: selectedLine,
                        onSelect: onSelect
                    )
                }
            } label: {
                rowContent.hoverEffect(isHovered: $isHovered)
            }
        } else {
            rowContent.hoverEffect(isHovered: $isHovered)
        }
    }

    private var rowContent: some View {
        Button {
            onSelect(item.line)
        } label: {
            Text(item.title.isEmpty ? String(localized: "(Untitled heading)") : item.title)
                .font(font(for: item.level))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .padding(.horizontal, Layout.outlineRowPaddingH)
                .padding(.vertical, Layout.outlineRowPaddingV)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: Layout.outlineRowCornerRadius, style: .continuous)
                        .fill(rowBackground)
                )
        }
        .buttonStyle(.plain)
    }

    /// 行背景色：选中 → 强调色半透明；hover → 次要背景半透明；默认透明。
    /// 用具体 Color 类型（非 AnyShapeStyle）避免热路径装箱。
    private var rowBackground: Color {
        if isSelected {
            return Color.accentColor.opacity(OutlineTint.selectedAlpha)
        }
        if isHovered {
            return Color(nsColor: .controlBackgroundColor).opacity(OutlineTint.hoverAlpha)
        }
        return .clear
    }

    /// 按 level 区分字号 / 权重，均以系统基准字号 × scale（语义化层级，不硬编码像素）。
    private func font(for level: Int) -> Font {
        let base = CGFloat(fontScale)
        switch level {
        case 1: return .system(size: Typography.baseSize * 1.15 * base, weight: .semibold)
        case 2: return .system(size: Typography.baseSize * 1.07 * base, weight: .medium)
        default: return .system(size: Typography.baseSize * base, weight: .regular)
        }
    }
}

/// 大纲行 hover 反馈（DisclosureGroup 分支与叶子分支共用，避免重复）。
private extension View {
    func hoverEffect(isHovered: Binding<Bool>) -> some View {
        onHover { hovering in
            withAnimation(.easeInOut(duration: 0.12)) {
                isHovered.wrappedValue = hovering
            }
        }
    }
}

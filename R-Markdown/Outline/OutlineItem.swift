//
//  OutlineItem.swift
//  R-Markdown
//
//  大纲数据模型 + 从 AST 提取标题树（行号 best-effort 兜底）。
//  供大纲栏展示与点击跳转使用，行号与 HTMLVisitor 的 data-source-line 对齐。
//

import Foundation
import Markdown

/// 大纲节点（标题、层级、源码行号、子节点）。
struct OutlineItem: Identifiable {
    /// 稳定标识：行号。源码未增删标题行时行号不变 → ForEach 保留行的 @State（折叠 / hover），
    /// 不再因每次防抖重渲染丢失折叠态。
    var id: Int { line }
    let level: Int
    let title: String
    let line: Int
    var children: [OutlineItem]? = nil
}

/// 大纲点击跳转请求：行号 + 递增序号。
/// 重复点同一标题（或换文件后点到同一行号）时行号不变，靠序号让编辑栏 / 预览再次响应。
struct OutlineJump: Equatable {
    let line: Int
    let serial: Int
}

enum OutlineExtractor {

    /// 从源码提取大纲树。
    static func extract(from source: String) -> [OutlineItem] {
        let total = lineCount(source)
        var flat: [(level: Int, title: String, line: Int)] = []
        collectHeadings(in: MarkdownParser.parse(source), into: &flat, totalLines: total)
        return buildTree(flat)
    }

    /// 递归收集所有 Heading（含层级、纯文本、行号）。
    private static func collectHeadings(
        in markup: Markup,
        into out: inout [(level: Int, title: String, line: Int)],
        totalLines: Int
    ) {
        for child in markup.children {
            if let heading = child as? Heading {
                out.append((heading.level, heading.displayText.trimmingCharacters(in: .whitespacesAndNewlines), lineOf(heading, totalLines: totalLines)))
            }
            collectHeadings(in: child, into: &out, totalLines: totalLines)
        }
    }

    /// best-effort 行号：range 取首行，nil 兜底为 1，越界 clamp。
    private static func lineOf(_ heading: Heading, totalLines: Int) -> Int {
        let line = heading.range?.lowerBound.line ?? 1
        return min(max(line, 1), totalLines)
    }

    /// 扁平 Heading 列表 → 嵌套树（按 level，递归；值类型下比栈更干净）。
    private static func buildTree(_ flat: [(level: Int, title: String, line: Int)]) -> [OutlineItem] {
        var index = 0
        return buildChildren(parentLevel: 0, flat: flat, index: &index)
    }

    private static func buildChildren(
        parentLevel: Int,
        flat: [(level: Int, title: String, line: Int)],
        index: inout Int
    ) -> [OutlineItem] {
        var result: [OutlineItem] = []
        while index < flat.count {
            let entry = flat[index]
            if entry.level <= parentLevel { break }
            index += 1
            let children = buildChildren(parentLevel: entry.level, flat: flat, index: &index)
            result.append(OutlineItem(
                level: entry.level,
                title: entry.title,
                line: entry.line,
                children: children.isEmpty ? nil : children
            ))
        }
        return result
    }

    private static func lineCount(_ source: String) -> Int {
        max(source.split(separator: "\n", omittingEmptySubsequences: false).count, 1)
    }
}

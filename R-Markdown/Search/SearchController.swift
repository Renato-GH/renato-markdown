//
//  SearchController.swift
//  R-Markdown
//
//  v1.4 统一搜索：每窗口一份，源码为唯一真相。
//  - 匹配忽略大小写 / 全半角（String.CompareOptions），n/m 按源码匹配数计；
//  - 编辑栏（temporary attributes）与预览栏（CSS Custom Highlight API）各自高亮全部，
//    当前项经行号 / data-source-line 两栏联动；大纲按「本节有匹配」过滤；
//  - 替换仍走系统 find bar（⌥⌘F），这里只负责把焦点交给编辑栏并带上搜索词。
//

import AppKit
import SwiftUI

/// 源码中的一处匹配：UTF-16 range（NSTextView 坐标）+ 1-based 行号（data-source-line 坐标）。
struct SearchMatch: Equatable {
    let range: NSRange
    let line: Int
}

/// 交给编辑栏 / 预览栏的高亮快照（值类型，经 ContentView 传参驱动视图更新）。
struct SearchHighlight: Equatable {
    /// 查询词（空 = 无搜索，清除高亮）。
    var query = ""
    var matches: [SearchMatch] = []
    var current: Int?
    /// 匹配 / 当前项变化的版本号：变了就重画高亮。
    var version = 0
    /// 跳转序号：变了就把当前项滚进视口（输入查询词、上 / 下一个）。
    var revealSerial = 0

    static let none = SearchHighlight()
}

@Observable
final class SearchController {

    /// 搜索栏是否显示。
    private(set) var isVisible = false

    /// 查询词（搜索栏 TextField 绑定）；变化即重新匹配并跳到光标后的第一个。
    var query = "" {
        didSet { if query != oldValue { recompute(reveal: true) } }
    }

    /// 当前高亮快照（隐藏时为空）。
    private(set) var highlight = SearchHighlight.none

    /// 请求搜索栏输入框获取焦点（⌘F 时递增）。
    private(set) var focusSerial = 0

    /// 编辑栏 NSTextView（EditorTextView 创建时登记；隐藏编辑栏后随视图释放为 nil）。
    @ObservationIgnored weak var editor: NSTextView?

    /// 最近一次匹配用的源码。
    @ObservationIgnored private var text = ""

    /// 高亮上限：单字母这类查询在长文档里匹配上万处，再多也看不过来，只拖慢两栏绘制。
    static let maxMatches = 5000

    private static let options: String.CompareOptions = [.caseInsensitive, .widthInsensitive]

    /// 有查询词且搜索栏显示（大纲过滤、高亮生效的条件）。
    var isActive: Bool { isVisible && !query.isEmpty }

    /// 计数文字：「3/12」「无结果」；超过上限显示「…/5000+」。
    var countLabel: String {
        guard isActive else { return "" }
        let matches = highlight.matches
        guard !matches.isEmpty else { return String(localized: "No results") }
        let total = matches.count >= Self.maxMatches ? "\(Self.maxMatches)+" : "\(matches.count)"
        return "\((highlight.current ?? 0) + 1)/\(total)"
    }

    /// 匹配所在行（大纲过滤用）。
    var matchLines: [Int] { highlight.matches.map(\.line) }

    // MARK: 命令

    /// ⌘F：显示搜索栏并聚焦输入框（已显示则重新聚焦、全选）。
    func show() {
        if !isVisible {
            isVisible = true
            recompute(reveal: true)
        }
        focusSerial += 1
    }

    /// Esc / 完成：隐藏并清除高亮（保留查询词，下次 ⌘F 还在），焦点交回编辑栏。
    func hide() {
        guard isVisible else { return }
        isVisible = false
        highlight = SearchHighlight(version: highlight.version + 1, revealSerial: highlight.revealSerial)
        if let editor { editor.window?.makeFirstResponder(editor) }
    }

    /// ⌘G / Return：下一个（循环）。搜索栏未开时先打开。
    func next() { step(by: 1) }

    /// ⇧⌘G / ⇧Return：上一个（循环）。
    func previous() { step(by: -1) }

    /// ⌘E：用编辑栏选中文字作为查询词。
    func useSelection() {
        guard let editor else { return }
        let range = editor.selectedRange()
        guard range.length > 0 else { return }
        let selected = (editor.string as NSString).substring(with: range)
        isVisible = true
        query = selected
        focusSerial += 1
    }

    /// ⌥⌘F：系统查找替换条（焦点交给编辑栏，查询词经查找剪贴板带过去）。
    func showReplace() {
        guard let editor else { return }
        if !query.isEmpty {
            let pasteboard = NSPasteboard(name: .find)
            pasteboard.clearContents()
            pasteboard.setString(query, forType: .string)
        }
        editor.window?.makeFirstResponder(editor)
        FindBar.perform(.showReplaceInterface)
    }

    /// 源码变化（编辑 / 打开 / 重载）：重新匹配，保持当前序号，不滚动。
    func update(text newText: String) {
        guard newText != text else { return }
        text = newText
        if isActive || !highlight.matches.isEmpty { recompute(reveal: false) }
    }

    // MARK: 匹配

    private func step(by delta: Int) {
        guard isVisible else { return show() }
        let count = highlight.matches.count
        guard count > 0 else { return }
        let current = highlight.current ?? (delta > 0 ? -1 : 0)
        var updated = highlight
        updated.current = ((current + delta) % count + count) % count
        updated.version += 1
        updated.revealSerial += 1
        highlight = updated
    }

    /// 重新匹配。reveal = 新查询：当前项取编辑栏光标后的第一个并滚过去；
    /// 否则（源码变了）保持当前序号，越界 clamp。
    private func recompute(reveal: Bool) {
        var updated = highlight
        updated.version += 1
        guard isVisible, !query.isEmpty else {
            updated.query = ""
            updated.matches = []
            updated.current = nil
            highlight = updated
            return
        }
        if let editor, editor.string != text { text = editor.string }
        let matches = Self.findMatches(of: query, in: text)
        updated.query = query
        updated.matches = matches
        if matches.isEmpty {
            updated.current = nil
        } else if reveal {
            let caret = editor?.selectedRange().location ?? 0
            updated.current = matches.firstIndex { $0.range.location >= caret } ?? 0
            updated.revealSerial += 1
        } else {
            updated.current = min(highlight.current ?? 0, matches.count - 1)
        }
        highlight = updated
    }

    /// 全文查找所有匹配（不重叠），同时累计行号（单遍扫换行，UTF-16 坐标）。
    static func findMatches(of query: String, in text: String) -> [SearchMatch] {
        let ns = text as NSString
        let length = ns.length
        var result: [SearchMatch] = []
        var searchFrom = 0
        var line = 1
        var lineCountedTo = 0
        while searchFrom < length, result.count < maxMatches {
            let found = ns.range(of: query, options: options, range: NSRange(location: searchFrom, length: length - searchFrom))
            guard found.location != NSNotFound, found.length > 0 else { break }
            line += newlineCount(in: ns, from: lineCountedTo, to: found.location)
            lineCountedTo = found.location
            result.append(SearchMatch(range: found, line: line))
            searchFrom = found.location + found.length
        }
        return result
    }

    private static func newlineCount(in ns: NSString, from start: Int, to end: Int) -> Int {
        var count = 0
        var loc = start
        while loc < end {
            let r = ns.range(of: "\n", range: NSRange(location: loc, length: end - loc))
            if r.location == NSNotFound { break }
            count += 1
            loc = r.location + 1
        }
        return count
    }
}

// MARK: - 大纲过滤

enum OutlineFilter {

    /// 保留「本节有匹配」的标题：本节 = 标题行到下一个标题（任意级）之前；
    /// 子孙有保留项的祖先也保留，维持层级。
    static func filter(_ items: [OutlineItem], matchLines: [Int]) -> [OutlineItem] {
        let sortedLines = matchLines.sorted()
        var headingLines: [Int] = []
        collectLines(items, into: &headingLines)
        headingLines.sort()
        return filter(items, sortedMatchLines: sortedLines, headingLines: headingLines)
    }

    private static func filter(_ items: [OutlineItem], sortedMatchLines: [Int], headingLines: [Int]) -> [OutlineItem] {
        items.compactMap { item in
            let children = item.children.map {
                filter($0, sortedMatchLines: sortedMatchLines, headingLines: headingLines)
            } ?? []
            let sectionEnd = headingLines.first { $0 > item.line } ?? Int.max
            let ownHit = sortedMatchLines.contains { $0 >= item.line && $0 < sectionEnd }
            guard ownHit || !children.isEmpty else { return nil }
            var kept = item
            kept.children = children.isEmpty ? nil : children
            return kept
        }
    }

    private static func collectLines(_ items: [OutlineItem], into out: inout [Int]) {
        for item in items {
            out.append(item.line)
            if let children = item.children { collectLines(children, into: &out) }
        }
    }
}

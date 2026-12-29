//
//  HTMLVisitor.swift
//  R-Markdown
//
//  ★ 全项目地基：AST → HTML。
//  - 块级元素注入 data-source-line（Markup.range 取行号 + 兜底：nil→最近祖先、越界 clamp）
//  - 代码 / 文本内容先 HTML 转义
//  - 原始 HTML（HTMLBlock / InlineHTML）经 HTMLSanitizer 白名单过滤
//  顺序：先转义 / 过滤，再注入 data-source-line。大纲、滚动同步、预览共用此输出。
//
//  注：swift-markdown 的 MarkupVisitor 是 protocol（mutating 方法），故本类型为 struct。
//

import Foundation
import Markdown

struct HTMLVisitor: MarkupVisitor {

    typealias Result = Void

    private var html = ""
    private let totalLines: Int
    private var cellIsHeader = false
    /// 当前表格各列对齐（GFM `:---:` 等），单元格按 indexInParent 取。
    private var columnAlignments: [Table.ColumnAlignment?] = []
    /// 已用过的标题锚点 → 出现次数（重名按 GitHub 规则加 -1、-2）。
    private var headingSlugs: [String: Int] = [:]

    /// 便利入口：解析源码并渲染为 HTML。
    static func render(_ source: String) -> String {
        let totalLines = max(source.split(separator: "\n", omittingEmptySubsequences: false).count, 1)
        var visitor = HTMLVisitor(totalLines: totalLines)
        visitor.visit(MarkdownParser.parse(source))
        return visitor.html
    }

    private init(totalLines: Int) {
        self.totalLines = totalLines
    }

    // MARK: 行号兜底

    /// best-effort：range 取首行；nil → 向上找最近有 range 的祖先；越界 clamp。
    private func sourceLine(_ markup: Markup) -> Int {
        if let range = markup.range {
            return clamp(range.lowerBound.line)
        }
        var node: Markup? = markup.parent
        while let current = node {
            if let r = current.range {
                return clamp(r.lowerBound.line)
            }
            node = current.parent
        }
        return 1
    }

    private func clamp(_ line: Int) -> Int {
        min(max(line, 1), totalLines)
    }

    /// 开块标签：注入 data-source-line + 额外属性。
    private mutating func openBlock(_ markup: Markup, tag: String, attributes: String = "") {
        let line = sourceLine(markup)
        let attr = attributes.isEmpty ? "" : " " + attributes
        html += "<\(tag) data-source-line=\"\(line)\"\(attr)>"
    }

    private mutating func visitChildren(_ markup: Markup) {
        for child in markup.children { visit(child) }
    }

    /// GitHub 式标题锚点：小写；只留字母 / 数字（含中文）/ 空格 / - / _；空格变 -；重名加 -1、-2。
    /// 让 README 目录里的 `[表格](#表格)` 这类页内链接能跳到对应标题。
    private mutating func headingID(_ heading: Heading) -> String {
        let base = String(heading.displayText.lowercased().unicodeScalars.compactMap { c -> Character? in
            if c == " " { return "-" }
            if c == "-" || c == "_" || CharacterSet.alphanumerics.contains(c) { return Character(c) }
            return nil
        })
        let count = headingSlugs[base, default: 0]
        headingSlugs[base] = count + 1
        return count == 0 ? base : "\(base)-\(count)"
    }

    // MARK: 兜底：未覆盖节点安全遍历子节点

    mutating func defaultVisit(_ markup: Markup) {
        visitChildren(markup)
    }

    // MARK: 块级元素

    mutating func visitDocument(_ document: Document) {
        visitChildren(document)
    }

    mutating func visitHeading(_ heading: Heading) {
        openBlock(heading, tag: "h\(heading.level)", attributes: "id=\"\(escapeAttribute(headingID(heading)))\"")
        visitChildren(heading)
        html += "</h\(heading.level)>\n"
    }

    mutating func visitParagraph(_ paragraph: Paragraph) {
        openBlock(paragraph, tag: "p")
        visitChildren(paragraph)
        html += "</p>\n"
    }

    mutating func visitCodeBlock(_ codeBlock: CodeBlock) {
        let lang = codeBlock.language ?? ""
        if lang == "mermaid" {
            // Mermaid 图表：输出 .mermaid 容器（mermaid.js 渲染为 SVG）；保留 data-source-line 供滚动同步
            openBlock(codeBlock, tag: "pre", attributes: "class=\"mermaid\"")
            html += "\(escapeHTML(codeBlock.code))</pre>\n"
            return
        }
        // 外层 .code-block 承载 data-source-line 与复制按钮，避免横向滚动代码时按钮跟着滚走
        openBlock(codeBlock, tag: "div", attributes: "class=\"code-block\"")
        let cls = lang.isEmpty ? "" : " class=\"language-\(escapeAttribute(lang))\""
        html += "<pre><code\(cls)>\(escapeHTML(codeBlock.code))</code></pre>"
        html += copyButtonHTML
        html += "</div>\n"
    }

    mutating func visitBlockQuote(_ blockQuote: BlockQuote) {
        openBlock(blockQuote, tag: "blockquote")
        visitChildren(blockQuote)
        html += "</blockquote>\n"
    }

    mutating func visitUnorderedList(_ unorderedList: UnorderedList) {
        openBlock(unorderedList, tag: "ul")
        visitChildren(unorderedList)
        html += "</ul>\n"
    }

    mutating func visitOrderedList(_ orderedList: OrderedList) {
        let start = orderedList.startIndex
        let attrs = start > 1 ? "start=\"\(start)\"" : ""
        openBlock(orderedList, tag: "ol", attributes: attrs)
        visitChildren(orderedList)
        html += "</ol>\n"
    }

    mutating func visitListItem(_ listItem: ListItem) {
        openBlock(listItem, tag: "li")
        if let checkbox = listItem.checkbox {
            html += checkboxHTML(checkbox)
        }
        visitChildren(listItem)
        html += "</li>\n"
    }

    mutating func visitThematicBreak(_ thematicBreak: ThematicBreak) {
        let line = sourceLine(thematicBreak)
        html += "<hr data-source-line=\"\(line)\">\n"
    }

    mutating func visitHTMLBlock(_ htmlBlock: HTMLBlock) {
        // 原始 HTML 块：经 sanitizer 过滤（best-effort，不强行注入 data-source-line）
        html += HTMLSanitizer.sanitize(htmlBlock.rawHTML)
        html += "\n"
    }

    // MARK: 表格（GFM）

    mutating func visitTable(_ table: Table) {
        openBlock(table, tag: "table")
        columnAlignments = table.columnAlignments
        visitChildren(table)
        html += "</table>\n"
    }

    mutating func visitTableHead(_ tableHead: Table.Head) {
        html += "<thead>"
        cellIsHeader = true
        visitChildren(tableHead)
        cellIsHeader = false
        html += "</thead>"
    }

    mutating func visitTableBody(_ tableBody: Table.Body) {
        guard !tableBody.isEmpty else { return }
        html += "<tbody>"
        visitChildren(tableBody)
        html += "</tbody>"
    }

    mutating func visitTableRow(_ tableRow: Table.Row) {
        html += "<tr>"
        visitChildren(tableRow)
        html += "</tr>"
    }

    mutating func visitTableCell(_ tableCell: Table.Cell) {
        guard tableCell.colspan > 0, tableCell.rowspan > 0 else { return }
        let tag = cellIsHeader ? "th" : "td"
        let col = tableCell.indexInParent
        let align: String = switch col < columnAlignments.count ? columnAlignments[col] : nil {
        case .left: " align=\"left\""
        case .center: " align=\"center\""
        case .right: " align=\"right\""
        case nil: ""
        }
        html += "<\(tag)\(align)>"
        visitChildren(tableCell)
        html += "</\(tag)>"
    }

    // MARK: 内联元素

    mutating func visitText(_ text: Text) {
        html += escapeHTML(text.string)
    }

    mutating func visitInlineCode(_ inlineCode: InlineCode) {
        html += "<code>\(escapeHTML(inlineCode.code))</code>"
    }

    mutating func visitStrong(_ strong: Strong) {
        html += "<strong>"; visitChildren(strong); html += "</strong>"
    }

    mutating func visitEmphasis(_ emphasis: Emphasis) {
        html += "<em>"; visitChildren(emphasis); html += "</em>"
    }

    mutating func visitStrikethrough(_ strikethrough: Strikethrough) {
        html += "<del>"; visitChildren(strikethrough); html += "</del>"
    }

    mutating func visitLink(_ link: Link) {
        var attrs = ""
        if let dest = HTMLSanitizer.safeURL(link.destination, for: .link) {
            attrs += " href=\"\(escapeAttribute(dest))\""
        }
        if let title = link.title, !title.isEmpty {
            attrs += " title=\"\(escapeAttribute(title))\""
        }
        html += "<a\(attrs)>"
        visitChildren(link)
        html += "</a>"
    }

    mutating func visitImage(_ image: Image) {
        var attrs = ""
        if let src = HTMLSanitizer.safeURL(image.source, for: .image) {
            attrs += " src=\"\(escapeAttribute(src))\""
        }
        let alt = image.displayText
        if !alt.isEmpty {
            attrs += " alt=\"\(escapeAttribute(alt))\""
        }
        if let title = image.title, !title.isEmpty {
            attrs += " title=\"\(escapeAttribute(title))\""
        }
        html += "<img\(attrs)>"
    }

    mutating func visitSoftBreak(_ softBreak: SoftBreak) {
        html += "\n"
    }

    mutating func visitLineBreak(_ lineBreak: LineBreak) {
        html += "<br>\n"
    }

    mutating func visitInlineHTML(_ inlineHTML: InlineHTML) {
        html += HTMLSanitizer.sanitizeInline(inlineHTML.rawHTML)
    }

    // MARK: 工具

    /// 代码块复制按钮（纯 SVG 无文本节点，不干扰统一搜索高亮；点击经 PreviewWebView 的 rmdCopy bridge 写剪贴板）。
    /// 带 button 标签与 data-rmd-copy 属性（均不在 HTMLSanitizer 白名单内），防止陌生 Markdown 内嵌 HTML 伪造按钮。
    /// 两种状态的文字都放在 data-* 里，由 PreviewWebView.copyListenerJS 读取，脚本里不写界面文字。
    private var copyButtonHTML: String {
        let label = escapeAttribute(String(localized: "Copy code"))
        let copiedLabel = escapeAttribute(String(localized: "Copied"))
        return """
        <button type="button" class="code-copy" data-rmd-copy data-label="\(label)" data-copied-label="\(copiedLabel)" aria-label="\(label)" title="\(label)">\
        <svg class="icon-copy" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">\
        <rect x="2.5" y="5.5" width="8" height="8" rx="1.5"/>\
        <path d="M5.5 5.5V4A1.5 1.5 0 0 1 7 2.5h5A1.5 1.5 0 0 1 13.5 4v5A1.5 1.5 0 0 1 12 10.5h-1.5"/>\
        </svg>\
        <svg class="icon-check" viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">\
        <path d="M3 8.5l3.2 3.2L13 4.8"/>\
        </svg>\
        </button>
        """
    }

    private func checkboxHTML(_ checkbox: Checkbox) -> String {
        switch checkbox {
        case .checked: return "<input type=\"checkbox\" checked disabled> "
        case .unchecked: return "<input type=\"checkbox\" disabled> "
        }
    }

    private func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private func escapeAttribute(_ s: String) -> String {
        escapeHTML(s).replacingOccurrences(of: "\"", with: "&quot;")
    }
}

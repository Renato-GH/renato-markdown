//
//  MarkdownParser.swift
//  R-Markdown
//
//  swift-markdown（Apple 官方，唯一第三方依赖）封装：文本 → Document(AST)。
//  Document(parsing:) 默认选项已含 GFM 的表格 / 删除线 / 任务列表（不含裸 URL 自动链接）。
//

import Markdown

enum MarkdownParser {

    /// 解析源码为 AST。
    ///
    /// 必须传 .disableSmartOpts：swift-markdown 默认开 cmark 的 CMARK_OPT_SMART，
    /// 会在解析层悄悄改字符（" → 弯引号、-- → –、... → …、' → 弯撇号），且 CJK
    /// 上下文里直引号配对错乱（"你好" → ”你好”，两个右引号）——编辑栏与预览栏
    /// 显示不一致。Markdown 工具应所见即所得，源码字符一律保真。
    static func parse(_ source: String) -> Document {
        Document(parsing: source, options: [.disableSmartOpts])
    }
}

extension Markup {
    /// 节点内的显示文本（大纲标题、图片 alt 共用）：文本与行内代码原样拼接（不带反引号），换行记为空格。
    /// 不叫 plainText：swift-markdown 的 InlineContainer.plainText 会保留行内代码反引号，且对标题 / 图片优先匹配。
    var displayText: String {
        var s = ""
        for child in children {
            if let t = child as? Text { s += t.string }
            else if let code = child as? InlineCode { s += code.code }
            else if child is SoftBreak || child is LineBreak { s += " " }
            else { s += child.displayText }
        }
        return s
    }
}

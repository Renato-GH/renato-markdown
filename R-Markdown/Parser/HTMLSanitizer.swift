//
//  HTMLSanitizer.swift
//  R-Markdown
//
//  对 Markdown 内嵌的原始 HTML（HTMLBlock / InlineHTML）做白名单过滤。
//  best-effort：剥离危险标签块、过滤属性、URL 协议白名单。
//  纵深防御的另两层在预览端：CSP（html_template）与导航拦截（PreviewWebView）。
//  纯 Foundation 实现（不引第三方），供 HTMLVisitor 调用。
//

import Foundation

enum HTMLSanitizer {

    /// 完全删除（连同内容）的标签。
    private static let dropWithContent: [String] = [
        "script", "style", "iframe", "object", "embed", "applet",
        "noscript", "template", "form"
    ]

    /// 允许保留的标签（其余标签名：删除标签、保留内部内容）。
    private static let allowedTags: Set<String> = [
        "a", "abbr", "b", "blockquote", "br", "caption", "cite", "code", "col",
        "colgroup", "dd", "del", "details", "dfn", "div", "dl", "dt", "em",
        "figcaption", "figure", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "i",
        "img", "ins", "kbd", "li", "mark", "ol", "p", "pre", "q", "s", "samp",
        "small", "span", "strong", "sub", "summary", "sup", "table", "tbody",
        "td", "tfoot", "th", "thead", "tr", "u", "ul", "var", "wbr"
    ]

    /// 允许的全局属性。
    private static let globalAttrs: Set<String> = ["class", "id", "title", "lang", "dir"]

    /// 特定标签允许的额外属性。
    private static let tagAttrs: [String: Set<String>] = [
        "a": ["href", "name", "target", "rel"],
        "img": ["src", "alt", "width", "height"],
        "td": ["colspan", "rowspan"],
        "th": ["colspan", "rowspan"],
        "col": ["span"],
        "colgroup": ["span"]
    ]

    // MARK: 入口

    static func sanitize(_ input: String) -> String {
        var s = input
        for tag in dropWithContent { s = dropTag(tag, s) }
        return rewriteTags(s)
    }

    static func sanitizeInline(_ input: String) -> String { sanitize(input) }

    // MARK: 实现

    /// 删除某标签及其内容（大小写不敏感，覆盖配对与自闭合两种形态）。
    private static func dropTag(_ tag: String, _ input: String) -> String {
        let patterns = [
            "<\(tag)\\b[^>]*>[\\s\\S]*?</\(tag)>",
            "<\(tag)\\b[^>]*/?>"
        ]
        var s = input
        for p in patterns {
            guard let re = try? NSRegularExpression(pattern: p, options: .caseInsensitive) else { continue }
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
        }
        return s
    }

    /// 逐标签重写：白名单过滤标签与属性。从后往前替换以保证 range 仍有效。
    /// 三种匹配：注释整段删除；完整标签走白名单；其余落单的 `<` 一律转义成文本。
    /// 最后一条是关键：整行没有 `>` 的标签（`<details open ontoggle=…`）匹配不到完整标签，
    /// 原样输出时浏览器会借后面块的 `>` 把它闭合，事件属性随之生效。
    private static func rewriteTags(_ input: String) -> String {
        guard let re = try? NSRegularExpression(pattern: #"<!--[\s\S]*?-->|</?[a-zA-Z][^>]*>|<"#, options: []) else {
            return input
        }
        let ns = input as NSString
        var pairs: [(NSRange, String)] = []
        re.enumerateMatches(in: input, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
            guard let m = m else { return }
            let token = ns.substring(with: m.range)
            let cleaned = token == "<" ? "&lt;" : token.hasPrefix("<!--") ? "" : cleanTag(token)
            pairs.append((m.range, cleaned))
        }
        var result = input
        for (range, cleaned) in pairs.reversed() {
            guard let r = Range(range, in: input) else { continue }
            result.replaceSubrange(r, with: cleaned)
        }
        return result
    }

    private static func cleanTag(_ tag: String) -> String {
        let isClosing = tag.hasPrefix("</")
        guard let nameMatch = tag.range(of: #"</?[a-zA-Z][^\s/>]*"#, options: .regularExpression) else {
            return ""
        }
        let name = tag[nameMatch].trimmingCharacters(in: CharacterSet(charactersIn: "<>/")).lowercased()

        if isClosing {
            return allowedTags.contains(name) ? "</\(name)>" : ""
        }
        guard allowedTags.contains(name) else { return "" } // 不允许的标签：移除标签、保留内容

        let allowed = globalAttrs.union(tagAttrs[name] ?? [])
        var kept: [String] = []
        for attr in parseAttributes(tag) {
            let key = attr.key.lowercased()
            guard allowed.contains(key) else { continue }
            if ["href", "src"].contains(key) {
                guard let safe = safeURL(attr.value, for: key == "src" ? .image : .link) else { continue }
                kept.append(#"\#(key)="\#(escapeAttr(safe))""#)
            } else {
                kept.append(#"\#(key)="\#(escapeAttr(attr.value))""#)
            }
        }
        let attrStr = kept.isEmpty ? "" : " " + kept.joined(separator: " ")
        let selfClose = tag.trimmingCharacters(in: .whitespaces).hasSuffix("/>") ? " /" : ""
        return "<\(name)\(attrStr)\(selfClose)>"
    }

    private struct Attr { let key: String; let value: String }

    /// 解析属性（key="v" / key='v' / key=v / key）。前导空白避免匹配到标签名。
    private static func parseAttributes(_ tag: String) -> [Attr] {
        let pattern = #"\s([a-zA-Z_:][-a-zA-Z0-9_:.]*)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = tag as NSString
        var out: [Attr] = []
        re.enumerateMatches(in: tag, range: NSRange(location: 0, length: ns.length)) { m, _, _ in
            guard let m = m else { return }
            let key = ns.substring(with: m.range(at: 1))
            let value = readGroup(m, in: ns, groups: [2, 3, 4])
            out.append(Attr(key: key, value: value))
        }
        return out
    }

    private static func readGroup(_ m: NSTextCheckingResult, in ns: NSString, groups: [Int]) -> String {
        for g in groups {
            let r = m.range(at: g)
            if r.location != NSNotFound { return ns.substring(with: r) }
        }
        return ""
    }

    enum URLKind { case link, image }

    /// URL 协议白名单（Markdown 链接 / 图片与内嵌 HTML 的 href / src 共用这一份）。
    /// 无协议（相对 / 绝对路径、#锚点、?查询）放行；有协议只放 http(s) / mailto，
    /// 图片另放栅格 data URI。返回清洗后的 URL，nil = 丢弃该属性。
    static func safeURL(_ value: String?, for kind: URLKind) -> String? {
        guard let value else { return nil }
        // 浏览器解析 URL 会删掉任意位置的 TAB / LF / CR、去掉首尾 C0 控制字符和空格；
        // 先按同样规则清洗再判协议，否则 `java<TAB>script:` 能绕过检查。
        let s = value.filter { $0 != "\t" && $0 != "\n" && $0 != "\r" }
            .trimmingCharacters(in: CharacterSet(charactersIn: "\u{0}"..."\u{20}"))
        guard !s.isEmpty else { return nil }
        guard let colon = s.firstIndex(of: ":") else { return s }
        let scheme = s[..<colon]
        // 冒号前已出现 / ? #：冒号属于路径或查询，不是协议
        if scheme.contains(where: { "/?#".contains($0) }) { return s }
        if ["http", "https", "mailto"].contains(scheme.lowercased()) { return s }
        if kind == .image,
           s.range(of: #"^data:image/(png|jpeg|gif|webp);base64,"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return s
        }
        return nil
    }

    private static func escapeAttr(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

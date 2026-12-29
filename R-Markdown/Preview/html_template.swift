//
//  html_template.swift
//  R-Markdown
//
//  预览页 HTML 骨架生成：styles.css / highlight.js / mermaid.js 全部内联，不依赖 baseURL
//  （baseURL 指向文档目录，只用于解析本地图片，见 LocalImageSchemeHandler）。
//  声明 color-scheme 让 CSS light-dark() 与 highlight 主题 @media (prefers-color-scheme) 生效。
//
//  v2 代码高亮：highlight.js（common 构建）常驻 <head>，不受编辑栏增量替换 <body> 影响；
//  浅/深两套官方主题用 @media (prefers-color-scheme) 隔离，跟随 app appearance。
//  主题颜色在第三方资源文件（highlight-light.css / highlight-dark.css）内，非本工程手写。
//

import Foundation

enum HTMLTemplate {

    /// 内容安全策略：脚本只认本页 nonce（挡住漏网的 on* 属性与 javascript: URL）；
    /// 禁止一切网络请求，图片只放本地 scheme / 网络图 / data URI。
    /// evaluateJavaScript 注入的脚本不受 script-src 约束，增量替换与滚动同步不受影响。
    private static func contentSecurityPolicy(nonce: String) -> String {
        [
            "default-src 'none'",
            "script-src 'nonce-\(nonce)'",
            "style-src 'unsafe-inline'",
            "img-src \(LocalImageSchemeHandler.scheme): https: http: data:",
            "font-src data:",
        ].joined(separator: "; ")
    }

    static func page(body: String) -> String {
        let nonce = UUID().uuidString
        return """
        <!DOCTYPE html>
        <html lang="zh">
        <head>
        <meta charset="utf-8">
        <meta name="color-scheme" content="light dark">
        <meta http-equiv="Content-Security-Policy" content="\(contentSecurityPolicy(nonce: nonce))">
        <style>\(css)</style>
        <script nonce="\(nonce)">\(highlightScript)</script>
        <script nonce="\(nonce)">\(mermaidScript)</script>
        <script nonce="\(nonce)">\(mermaidNoAutoStart)</script>
        </head>
        <body>\(body)</body>
        </html>
        """
    }

    /// 预览样式：styles.css + 代码高亮主题（浅/深双套）。
    static let css: String = {
        var parts: [String] = []

        // 基础样式；缺失时回退极简样式
        if let base = loadResource("styles", "css") {
            parts.append(base)
        } else {
            parts.append("body{font-family:-apple-system,sans-serif;padding:1rem;line-height:1.6;}")
        }

        // highlight.js 主题：@media prefers-color-scheme 隔离浅/深，跟随 app appearance
        if let light = loadResource("highlight-light", "css") {
            parts.append("@media (prefers-color-scheme: light) {\n\(light)\n}")
        }
        if let dark = loadResource("highlight-dark", "css") {
            parts.append("@media (prefers-color-scheme: dark) {\n\(dark)\n}")
        }

        // 覆盖：highlight 主题给 pre code.hljs 设了 padding:1em，与 pre 自身 padding 叠加会双倍内边距 → 归零
        parts.append("pre code.hljs{padding:0}")

        return parts.joined(separator: "\n")
    }()

    /// 代码高亮脚本（highlight.js common，常驻 head；缺失时空字符串，预览仍可用，仅不高亮）。
    static let highlightScript: String = loadResource("highlight", "js") ?? ""

    /// Mermaid 图表脚本（常驻 head；缺失时空字符串，mermaid 代码块退化为普通代码块）。
    static let mermaidScript: String = loadResource("mermaid", "js") ?? ""

    /// 关掉 Mermaid 的自动渲染：它会在页面 load 时抢先用默认浅色主题画完，didFinish 里按深浅色设置的主题就不再生效。
    private static let mermaidNoAutoStart = "if (window.mermaid) { mermaid.initialize({ startOnLoad: false }); }"

    /// 从 bundle 读取资源文本。
    private static func loadResource(_ name: String, _ ext: String) -> String? {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext),
              let content = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return content
    }
}

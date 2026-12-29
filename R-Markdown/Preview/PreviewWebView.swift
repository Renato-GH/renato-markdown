//
//  PreviewWebView.swift
//  R-Markdown
//
//  NSViewRepresentable 包裹 WKWebView：渲染经 sanitization 的 HTML。
//  首次完整加载；后续编辑用 evaluateJavaScript 增量替换 <body>，避免白屏闪烁。
//  大纲点击 / 编辑滚动 → 定位 [data-source-line] scrollIntoView。
//  v2：字号缩放（<html> font-size 驱动 rem）；代码高亮（highlightAll）；
//      双向同步——预览滚动经 WKScriptMessageHandler 回调编辑栏（程序化滚动防回环）。
//  安全：导航全部拦截（链接交给系统浏览器 / 本 App），页面只做渲染；CSP 见 html_template。
//  本地图片：baseURL 指向文档目录的 rmd-file scheme（LocalImageSchemeHandler）。
//  v1.4 统一搜索：CSS Custom Highlight API 高亮渲染后文本里的匹配（best-effort，计数以源码为准），
//      当前项按 data-source-line 定位到所在块；body 增量替换后重画。
//  v1.5 代码块复制：rmdCopy bridge 经主页面不可伪造按钮校验（button + data-rmd-copy + data-source-line）
//      把直接子 <pre><code> 文本写入系统剪贴板，空串忽略。
//

import AppKit
import SwiftUI
import WebKit

struct PreviewWebView: NSViewRepresentable {

    let html: String

    /// 页面 baseURL（文档目录，见 LocalImageSchemeHandler）；变化时整页重载。
    var baseURL: URL? = nil

    /// 点击大纲跳转请求。
    var outlineJump: OutlineJump? = nil

    /// 编辑栏滚动驱动的预览同步行号（单向 编辑→预览）。
    var editorScrollLine: Int? = nil

    /// 字号缩放系数（与编辑 / 大纲统一）。
    var fontScale: Double = 1.0

    /// 统一搜索高亮快照。
    var searchHighlight: SearchHighlight = .none

    /// 预览滚动回调（顶部可见块行号，驱动编辑栏 双向同步 预览→编辑）。
    var onPreviewScroll: ((Int) -> Void)? = nil

    /// 在本 App 打开 Markdown 文件：(url, 是否替换本窗口)。
    /// 点击文内 .md 链接 → 新窗口（保留当前文档，便于对照）；拖文件到预览栏 → 替换（与拖入窗口一致）。
    var onOpenMarkdown: ((URL, Bool) -> Void)? = nil

    /// rem 基准字号（CSS em/rem 相对它）。
    static let baseRemSize: Double = Typography.previewBasePx

    /// 预览→编辑 回调 bridge 名称（JS postMessage 与 Swift add 用同一名字）。
    private static let scrollBridge = "rmdScroll"

    /// 代码块复制回调 bridge 名称（JS postMessage → Swift 写 NSPasteboard，绕开自定义 scheme 非安全上下文限制）。
    private static let copyBridge = "rmdCopy"

    /// 复制成功对勾反馈停留时长（毫秒）。
    private static let copyFeedbackDurationMs = 1500

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // Updated to the non‑deprecated API for enabling JavaScript.
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        // 预览→编辑 / 代码块复制 回调 bridge
        let uc = WKUserContentController()
        uc.add(context.coordinator, name: Self.scrollBridge)
        uc.add(context.coordinator, name: Self.copyBridge)
        config.userContentController = uc
        config.setURLSchemeHandler(LocalImageSchemeHandler(), forURLScheme: LocalImageSchemeHandler.scheme)

        let webView = MarkdownDropWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        let coord = context.coordinator
        webView.onDropMarkdown = { [weak coord] urls in
            for (index, url) in urls.enumerated() { coord?.onOpenMarkdown?(url, index == 0) }
        }
        coord.lastHTML = html
        coord.lastBaseURL = baseURL
        coord.fontScale = fontScale
        coord.onPreviewScroll = onPreviewScroll
        coord.onOpenMarkdown = onOpenMarkdown
        coord.load(webView)
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        let coord = context.coordinator
        coord.onPreviewScroll = onPreviewScroll
        coord.onOpenMarkdown = onOpenMarkdown

        // 1. HTML 变化：就绪时增量替换；baseURL 变了（换了目录的文件）整页加载；
        //    整页加载进行中则只记下最新内容，由 didFinish 补一次增量替换。
        //    不在加载途中再发第二次整页加载：两次同 URL 的 loadHTMLString 谁先完成不确定，
        //    状态恢复（先空内容、紧接真内容）时曾出现预览停在空页。
        if coord.lastHTML != html || coord.lastBaseURL != baseURL {
            let baseChanged = coord.lastBaseURL != baseURL
            coord.lastHTML = html
            coord.lastBaseURL = baseURL
            if baseChanged {
                coord.load(webView)
            } else if coord.isReady {
                Coordinator.replaceBody(in: webView, with: html)
                coord.invalidateSearchHighlight() // 旧节点已被替换，高亮要重画
            } else {
                coord.htmlChangedDuringLoad = true
            }
        }

        // 2. 大纲跳转 / 编辑栏同步 / 字号：记下期望值，页面就绪就应用；未就绪由 didFinish 补上
        coord.outlineJump = outlineJump
        coord.editorScrollLine = editorScrollLine
        coord.fontScale = fontScale
        coord.searchHighlight = searchHighlight
        if coord.isReady { coord.applyPending(webView) }
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
    }

    /// 定位第 line 行对应的预览元素：精确行优先，否则取最近 data-source-line ≤ line。
    /// 程序化滚动后设 rmdProgrammatic，抑制预览 scroll 事件回环（避免 预览→编辑→预览 循环）。
    private static func scrollToLineJS(_ line: Int) -> String {
        """
        (function(){
            var exact = document.querySelector('[data-source-line="\(line)"]');
            if (exact) { exact.scrollIntoView({block:'start'}); }
            else {
                var best = null, bestLine = 0;
                document.querySelectorAll('[data-source-line]').forEach(function(e){
                    var l = parseInt(e.getAttribute('data-source-line'));
                    if (l <= \(line) && l > bestLine) { bestLine = l; best = e; }
                });
                if (best) best.scrollIntoView({block:'start'});
            }
            window.rmdProgrammatic = true;
            setTimeout(function(){ window.rmdProgrammatic = false; }, 120);
        })();
        """
    }

    /// 预览滚动监听：节流 50ms，读顶部可见块行号，postMessage 回 Swift。
    /// rmdProgrammatic 期间忽略（程序化滚动不反向驱动，防回环）。
    private static let scrollListenerJS = """
    (function(){
        if (window.__rmdScrollBound) return;
        window.__rmdScrollBound = true;
        var timer = null;
        var topTolerance = 80;
        window.addEventListener('scroll', function(){
            if (window.rmdProgrammatic) return;
            if (timer) clearTimeout(timer);
            timer = setTimeout(function(){
                var best = 0;
                document.querySelectorAll('[data-source-line]').forEach(function(e){
                    if (e.getBoundingClientRect().top <= topTolerance) {
                        var l = parseInt(e.getAttribute('data-source-line'));
                        if (!isNaN(l) && l > best) best = l;
                    }
                });
                if (best > 0) {
                    window.webkit.messageHandlers.rmdScroll.postMessage(best);
                }
            }, 50);
        }, true);
    })();
    """

    /// 代码块复制监听（window 级事件委托，body 增量替换不受影响）：
    /// 仅认 HTMLVisitor 生成的 button[data-rmd-copy] 与带 data-source-line 的 .code-block 直接子 <pre><code>
    /// （sanitizer 剥离 button 与 data-*，防止陌生 HTML 伪造按钮写剪贴板）；去掉 cmark 附带的末尾单个换行，空串忽略。
    private static let copyListenerJS = """
    (function(){
        if (window.__rmdCopyBound) return;
        window.__rmdCopyBound = true;
        document.addEventListener('click', function(e){
            var btn = e.target && e.target.closest && e.target.closest('button.code-copy[data-rmd-copy]');
            if (!btn || btn.tagName !== 'BUTTON' || !btn.hasAttribute('data-rmd-copy')) return;
            var block = btn.closest('.code-block[data-source-line]');
            var code = block && block.querySelector(':scope > pre > code');
            if (!code) return;
            var text = code.textContent.replace(/\\n$/, '');
            if (!text) return;
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(copyBridge)) {
                window.webkit.messageHandlers.\(copyBridge).postMessage(text);
            }
            btn.classList.add('copied');
            btn.setAttribute('aria-label', btn.dataset.copiedLabel);
            btn.setAttribute('title', btn.dataset.copiedLabel);
            if (btn._rmdCopyTimer) clearTimeout(btn._rmdCopyTimer);
            btn._rmdCopyTimer = setTimeout(function(){
                btn.classList.remove('copied');
                btn.setAttribute('aria-label', btn.dataset.label);
                btn.setAttribute('title', btn.dataset.label);
                btn._rmdCopyTimer = null;
            }, \(copyFeedbackDurationMs));
        });
    })();
    """

    /// Mermaid 渲染：外观全用 Mermaid 自带主题（深色 dark / 浅色 default），不写自定义样式；securityLevel 默认 strict（防危险 HTML）。
    /// 渲染后 <pre> 里的源码会被 SVG 顶掉，先存在元素上；系统切换深浅色时还原源码再重画（直接重跑会报语法错误）。
    /// 每次渲染排队执行，免得切换主题时与上一轮互相覆盖。单张图写错由 Mermaid 在原位画出提示，不影响其他图。
    private static let mermaidRenderJS = """
    (function(){
        if (!window.mermaid || window.rmdRenderMermaid) return;
        var dark = window.matchMedia('(prefers-color-scheme: dark)');
        var queue = Promise.resolve();
        window.rmdRenderMermaid = function(redraw) {
            queue = queue.then(function(){
                mermaid.initialize({ startOnLoad: false, theme: dark.matches ? 'dark' : 'default' });
                document.querySelectorAll('pre.mermaid').forEach(function(el){
                    if (el.rmdSource === undefined) { el.rmdSource = el.textContent; }
                    else if (redraw) {
                        el.textContent = el.rmdSource;
                        el.removeAttribute('data-processed');
                    }
                });
                return mermaid.run({ querySelector: 'pre.mermaid' });
            }).catch(function(){});
        };
        dark.addEventListener('change', function(){ rmdRenderMermaid(true); });
    })();
    """

    /// 统一搜索高亮：rmdSearch(query, 各匹配源码行号, 当前序号, 是否滚动)。window 级，body 替换后仍在。
    /// 文本按块拼接（块间插 \u0000，免得跨段落拼出假匹配），逐字折叠大小写 / 全角 ASCII，
    /// 与 Swift 端 .caseInsensitive + .widthInsensitive 对齐且不改变长度（下标可直接映射回节点）。
    /// 当前项：取 data-source-line ≤ 当前行的最近块，按「本块内第几个源码匹配」挑块内第 k 个高亮；
    /// 匹配若在链接地址等渲染后不可见处，块内找不到就只滚到该块。
    private static let searchJS = """
    (function(){
        if (window.rmdSearch) return;
        var BLOCK = 'p,li,h1,h2,h3,h4,h5,h6,td,th,pre,blockquote,dt,dd,figcaption,summary,div';
        function fold(s) {
            var out = '';
            for (var i = 0; i < s.length; i++) {
                var c = s.charCodeAt(i), ch;
                if (c >= 0xFF01 && c <= 0xFF5E) ch = String.fromCharCode(c - 0xFEE0);
                else if (c === 0x3000) ch = ' ';
                else ch = s[i];
                var lower = ch.toLowerCase();
                out += lower.length === 1 ? lower : ch;
            }
            return out;
        }
        window.rmdSearch = function(query, lines, cur, reveal, limit) {
            if (!window.CSS || !CSS.highlights) return;
            CSS.highlights.delete('rmd-search');
            CSS.highlights.delete('rmd-search-current');
            if (!query) return;
            var q = fold(query);
            var walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT, {
                acceptNode: function(n) {
                    var p = n.parentElement;
                    if (!p || p.closest('script,style,.mermaid,.code-copy')) return NodeFilter.FILTER_REJECT;
                    return NodeFilter.FILTER_ACCEPT;
                }
            });
            var text = '', nodes = [], starts = [], lastBlock = null, n;
            while ((n = walker.nextNode())) {
                var block = n.parentElement.closest(BLOCK);
                if (nodes.length && block !== lastBlock) text += '\\u0000';
                lastBlock = block;
                starts.push(text.length);
                nodes.push(n);
                text += fold(n.data);
            }
            function locate(pos, isEnd) {
                var lo = 0, hi = starts.length - 1;
                while (lo < hi) {
                    var mid = (lo + hi + 1) >> 1;
                    if (starts[mid] < pos || (!isEnd && starts[mid] === pos)) lo = mid; else hi = mid - 1;
                }
                return { node: nodes[lo], offset: Math.min(pos - starts[lo], nodes[lo].data.length) };
            }
            var ranges = [], from = 0, at;
            while (ranges.length < limit && (at = text.indexOf(q, from)) !== -1) {
                var a = locate(at, false), b = locate(at + q.length, true);
                var r = new Range();
                r.setStart(a.node, a.offset);
                r.setEnd(b.node, b.offset);
                ranges.push(r);
                from = at + q.length;
            }
            if (ranges.length) CSS.highlights.set('rmd-search', new Highlight(...ranges));
            if (cur < 0 || cur >= lines.length) return;
            var line = lines[cur], blockEl = null, blockLine = 0;
            document.querySelectorAll('[data-source-line]').forEach(function(e){
                var l = parseInt(e.getAttribute('data-source-line'));
                if (l <= line && l >= blockLine) { blockLine = l; blockEl = e; }
            });
            var target = null;
            if (blockEl) {
                var k = 0;
                for (var i = 0; i < cur; i++) if (lines[i] >= blockLine) k++;
                var inBlock = ranges.filter(function(r){ return blockEl.contains(r.startContainer); });
                target = inBlock[Math.min(k, inBlock.length - 1)] || null;
            }
            if (target) {
                var h = new Highlight(target);
                h.priority = 1;
                CSS.highlights.set('rmd-search-current', h);
            }
            if (!reveal) return;
            var el = target || blockEl;
            if (!el) return;
            var rect = el.getBoundingClientRect(), vh = window.innerHeight;
            var comfortTop = vh * \(Layout.searchRevealFraction / 2), comfortBottom = vh - comfortTop;
            var mid = (rect.top + rect.bottom) / 2;
            if (mid >= comfortTop && mid <= comfortBottom) return;
            window.rmdProgrammatic = true;
            window.scrollTo(0, window.scrollY + rect.top - vh * \(Layout.searchRevealFraction));
            setTimeout(function(){ window.rmdProgrammatic = false; }, 120);
        };
    })();
    """

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        var lastHTML: String = ""
        var lastBaseURL: URL? = nil
        var isReady = false
        /// 最近一次整页加载的导航：只认它的完成回调（被取代的旧加载忽略）。
        private var currentNavigation: WKNavigation?
        /// 整页加载途中 HTML 又变了：didFinish 时把 lastHTML 补进 body。
        var htmlChangedDuringLoad = false

        // 期望状态（updateNSView 写入）与已应用状态：未就绪时到达的请求留到 didFinish 再应用，不丢。
        var outlineJump: OutlineJump? = nil
        var editorScrollLine: Int? = nil
        var fontScale: Double = 1.0
        private var appliedOutlineJump: OutlineJump? = nil
        private var appliedEditorScrollLine: Int? = nil
        private var appliedFontScale: Double = -1
        var searchHighlight: SearchHighlight = .none
        private var appliedSearchVersion = -1
        private var appliedSearchReveal = 0
        var onPreviewScroll: ((Int) -> Void)? = nil
        var onOpenMarkdown: ((URL, Bool) -> Void)? = nil

        /// 整页加载当前 HTML（首次 / baseURL 变化 / WebContent 进程重启）。
        func load(_ webView: WKWebView) {
            isReady = false
            htmlChangedDuringLoad = false
            currentNavigation = webView.loadHTMLString(HTMLTemplate.page(body: lastHTML), baseURL: lastBaseURL)
        }

        /// 增量替换 body 内容，随后重新高亮代码块、渲染 Mermaid。
        /// highlight.js 库常驻 <head> 不受 body 替换影响；替换后需重跑 highlightAll 高亮新内容。
        static func replaceBody(in webView: WKWebView, with body: String) {
            webView.evaluateJavaScript("""
            \(setBodyJS(body))
            if (window.hljs) { hljs.highlightAll(); }
            if (window.rmdRenderMermaid) { rmdRenderMermaid(); }
            """)
        }

        /// 只替换 body（转义 JS 模板字符串）；didFinish 补内容时用，高亮与 Mermaid 由其后统一处理。
        private static func setBodyJS(_ body: String) -> String {
            let escaped = body
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "`", with: "\\`")
                .replacingOccurrences(of: "$", with: "\\$")
            return "document.body.innerHTML = `\(escaped)`;"
        }

        /// 应用尚未生效的大纲跳转 / 编辑栏同步行 / 字号（仅在页面就绪时调用）。
        /// 跳转与同步均为程序化滚动，scrollToLineJS 内设 rmdProgrammatic 抑制回环。
        func applyPending(_ webView: WKWebView) {
            if let jump = outlineJump, jump != appliedOutlineJump {
                appliedOutlineJump = jump
                webView.evaluateJavaScript(PreviewWebView.scrollToLineJS(jump.line))
            }
            if let line = editorScrollLine, line != appliedEditorScrollLine {
                appliedEditorScrollLine = line
                webView.evaluateJavaScript(PreviewWebView.scrollToLineJS(line))
            }
            if fontScale != appliedFontScale {
                // 设 <html> font-size = rem 基准 × scale（px），驱动全局 em/rem 等比缩放。
                let px = Int((PreviewWebView.baseRemSize * fontScale).rounded())
                webView.evaluateJavaScript("document.documentElement.style.fontSize = '\(px)px';")
                appliedFontScale = fontScale
            }
            if searchHighlight.version != appliedSearchVersion {
                appliedSearchVersion = searchHighlight.version
                let reveal = searchHighlight.revealSerial != appliedSearchReveal
                appliedSearchReveal = searchHighlight.revealSerial
                webView.evaluateJavaScript(Self.searchCallJS(searchHighlight, reveal: reveal))
            }
        }

        /// 页面内容被替换（增量 / 整页）：下次 applyPending 重画搜索高亮（不滚动）。
        func invalidateSearchHighlight() { appliedSearchVersion = -1 }

        /// rmdSearch 调用：参数经 JSON 编码（查询词里的引号 / 反斜杠 / 换行都安全）。
        private static func searchCallJS(_ highlight: SearchHighlight, reveal: Bool) -> String {
            let args: [Any] = [
                highlight.query,
                highlight.matches.map(\.line),
                highlight.current ?? -1,
                reveal,
                SearchController.maxMatches,
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: args),
                  let json = String(data: data, encoding: .utf8) else { return "" }
            return "if (window.rmdSearch) { rmdSearch.apply(null, \(json)); }"
        }

        /// 当前页面 URL（loadHTMLString 的 baseURL；新文档无目录时为 about:blank）。
        private var pageURL: URL { lastBaseURL ?? URL(string: "about:blank")! }

        /// WebContent 进程崩溃或被系统回收：页面已没了，按当前内容重新加载，否则预览永久空白。
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            load(webView)
        }

        /// 导航拦截：预览栏只显示本页，任何跳转都不在预览栏里发生。
        /// - 本页加载（baseURL / about:blank）与页内 #锚点放行；
        /// - 点击 http(s) / mailto → 系统默认程序；点击本地 .md → 本 App 新窗口；其他本地文件 → Finder 中显示（不直接打开，免得链接触发可执行文件）；
        /// - 文件拖到预览栏（WebKit 会把它当导航）→ .md 在本窗口打开，其余忽略；
        /// - 后退 / 重新加载 / 表单等一律拦下。
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
            switch navigationAction.navigationType {
            case .linkActivated:
                if url.fragment != nil, Self.stripFragment(url) == Self.stripFragment(pageURL) {
                    return decisionHandler(.allow)
                }
                decisionHandler(.cancel)
                openLink(url)
            case .other:
                if Self.stripFragment(url) == Self.stripFragment(pageURL) {
                    return decisionHandler(.allow)
                }
                decisionHandler(.cancel)
            default:
                decisionHandler(.cancel)
            }
        }

        private func openLink(_ url: URL) {
            switch url.scheme?.lowercased() {
            case "http", "https", "mailto":
                NSWorkspace.shared.open(url)
            case LocalImageSchemeHandler.scheme:
                guard let file = LocalImageSchemeHandler.fileURL(for: url) else { return }
                if AppModel.isMarkdown(file) {
                    onOpenMarkdown?(file, false)
                } else if FileManager.default.fileExists(atPath: file.path) {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                }
            default:
                break
            }
        }

        private static func stripFragment(_ url: URL) -> URL {
            guard var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
            c.fragment = nil
            return c.url ?? url
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard navigation === currentNavigation else { return } // 被取代的旧加载
            isReady = true
            if htmlChangedDuringLoad {
                htmlChangedDuringLoad = false
                webView.evaluateJavaScript(Self.setBodyJS(lastHTML))
            }
            // 首屏高亮：head 的 highlight.js 已就绪，高亮所有 <pre><code>
            webView.evaluateJavaScript("if (window.hljs) { hljs.highlightAll(); }")
            // Mermaid 图表：装好渲染函数（window 级，含深浅色切换监听）+ 渲染所有 .mermaid
            webView.evaluateJavaScript(PreviewWebView.mermaidRenderJS)
            webView.evaluateJavaScript("if (window.rmdRenderMermaid) { rmdRenderMermaid(); }")
            // 注入预览滚动监听与代码块复制监听（window 级，body 增量替换不影响）
            webView.evaluateJavaScript(PreviewWebView.scrollListenerJS)
            webView.evaluateJavaScript(PreviewWebView.copyListenerJS)
            // 统一搜索函数（window 级）；整页加载后高亮全部丢失，重画
            webView.evaluateJavaScript(PreviewWebView.searchJS)
            invalidateSearchHighlight()
            // 整页加载后 <html> 字号回到默认，需重设
            appliedFontScale = -1
            applyPending(webView)
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame else { return }
            switch message.name {
            case PreviewWebView.scrollBridge:
                // 只收主页面的数值消息；NaN / 无穷 / 超大值直接 Int() 会 trap 崩掉整个 App，先挡掉。
                guard let v = (message.body as? NSNumber)?.doubleValue,
                      v.isFinite, v >= 1, v <= Double(Int32.max) else { return }
                onPreviewScroll?(Int(v))
            case PreviewWebView.copyBridge:
                guard let text = message.body as? String, !text.isEmpty else { return }
                let pb = NSPasteboard.general
                pb.clearContents()
                _ = pb.setString(text, forType: .string)
            default:
                break
            }
        }
    }
}

/// 拖 .md 到预览栏：WKWebView 自己接管拖放（不经 SwiftUI 的 onDrop），默认行为是把页面导航到
/// 该文件，被导航拦截取消后什么也不发生。这里先截下 Markdown 文件，与拖入窗口其他位置一致：
/// 首个替换本窗口，其余各开新窗口。其他拖放（文字、非 .md 文件）仍交给 WebKit。
final class MarkdownDropWebView: WKWebView {

    var onDropMarkdown: (([URL]) -> Void)?

    private func markdownURLs(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        return urls.filter(AppModel.isMarkdown)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        markdownURLs(sender).isEmpty ? super.draggingEntered(sender) : .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        markdownURLs(sender).isEmpty ? super.draggingUpdated(sender) : .copy
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        markdownURLs(sender).isEmpty ? super.prepareForDragOperation(sender) : true
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let urls = markdownURLs(sender)
        guard !urls.isEmpty else { return super.performDragOperation(sender) }
        onDropMarkdown?(urls)
        return true
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        if let sender, !markdownURLs(sender).isEmpty { return }
        super.concludeDragOperation(sender)
    }
}

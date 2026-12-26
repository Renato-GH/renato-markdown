//
//  LocalImageSchemeHandler.swift
//  R-Markdown
//
//  预览页的本地图片通道：页面 baseURL 设为 `rmd-file://local/<文档所在目录>/`，
//  相对路径（./img/a.png）与绝对路径（/Users/…/a.png）都自然解析成同一 scheme 下的文件系统路径，
//  由本 handler 读盘返回。只放行图片类型——页面里即便混入别的引用也读不到文本 / 脚本文件。
//
//  不用 file:// baseURL：loadHTMLString 的页面对本地目录的读权限不可靠（WebContent 进程沙盒），
//  自定义 scheme 由 App 进程读盘，行为确定。
//

import Foundation
import UniformTypeIdentifiers
import WebKit

final class LocalImageSchemeHandler: NSObject, WKURLSchemeHandler {

    static let scheme = "rmd-file"
    private static let host = "local"

    /// 文档所在目录对应的页面 baseURL；未保存的新文档没有目录，返回 nil（页面为 about:blank）。
    static func baseURL(forDocument url: URL?) -> URL? {
        guard let dir = url?.deletingLastPathComponent() else { return nil }
        var c = URLComponents()
        c.scheme = scheme
        c.host = host
        let path = dir.path(percentEncoded: false)
        c.path = path.hasSuffix("/") ? path : path + "/"
        return c.url
    }

    /// 本 scheme 的 URL → 本地文件 URL（其他 scheme 返回 nil）。
    static func fileURL(for url: URL) -> URL? {
        guard url.scheme == scheme else { return nil }
        return URL(fileURLWithPath: url.path(percentEncoded: false))
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              let file = Self.fileURL(for: url),
              let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        // 同步读盘：Markdown 里的图片通常不大，换来不必处理 stop 与异步回调的竞态。
        urlSchemeTask.didReceive(URLResponse(
            url: url, mimeType: type.preferredMIMEType,
            expectedContentLength: data.count, textEncodingName: nil
        ))
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}

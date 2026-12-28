//
//  MarkdownDocument.swift
//  R-Markdown
//
//  单个打开的 Markdown 文档：路径、内容、编码、行结束符、BOM、脏状态、mtime。
//  编辑栏内部统一用 LF；保存时还原为原始行结束符与编码，避免无谓 diff。
//

import Foundation

/// 文档的行结束符类型（写回时保持原样）。
enum LineEnding: Sendable {
    case lf
    case crlf
}

/// Markdown 文档模型（@Observable，供 SwiftUI 观察）。
@Observable
final class MarkdownDocument {

    // MARK: 状态

    /// 文件 URL（未保存的新文档为 nil）。
    var fileURL: URL?

    /// 编辑栏内容（内部统一规范化为 LF）。
    var text: String = ""

    /// 上次读取 / 保存的内容快照，用于判断脏状态。
    private(set) var savedSnapshot: String = ""

    /// 读出 / 写回使用的文本编码。
    private(set) var encoding: String.Encoding = .utf8

    /// 文件是否带 UTF-8 BOM。
    private(set) var hasBOM: Bool = false

    /// 原始行结束符。
    private(set) var lineEnding: LineEnding = .lf

    /// 上次读 / 写记录的文件修改时间（外部修改检测 v2 用）。
    private(set) var fileModificationDate: Date?

    init() {}

    // MARK: 派生

    /// 显示名（去掉扩展名的文件名；无文件时为"未命名"）。
    var displayName: String {
        fileURL?.deletingPathExtension().lastPathComponent ?? String(localized: "Untitled")
    }

    /// 是否有未保存修改。
    var isDirty: Bool { text != savedSnapshot }

    // MARK: 读取

    /// 从 URL 加载：解码（处理 BOM / 编码检测）、记录行结束符、规范化为 LF。
    func load(from url: URL) throws {
        let data = try Data(contentsOf: url)
        let decoded = try Self.decode(data: data)

        hasBOM = decoded.hasBOM
        encoding = decoded.encoding
        lineEnding = Self.detectLineEnding(in: decoded.text)
        fileURL = url
        text = Self.normalize(decoded.text)
        savedSnapshot = text

        fileModificationDate = Self.modificationDate(of: url)
    }

    /// 磁盘上的修改时间（文件不存在 / 读不到为 nil）。读写记录与外部修改检测共用。
    static func modificationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    // MARK: 保存

    /// 写盘：还原行结束符与编码（含 BOM），更新快照与 mtime。
    /// - Parameter url: 目标 URL；nil 时写回 `fileURL`（无文件则抛错）。
    func save(to url: URL? = nil) throws {
        guard let target = url ?? fileURL else {
            throw MarkdownDocumentError.noTargetURL
        }
        let data = try Self.encode(text: text, encoding: encoding, lineEnding: lineEnding, hasBOM: hasBOM)
        try data.write(to: target, options: .atomic)

        fileURL = target
        savedSnapshot = text
        fileModificationDate = Self.modificationDate(of: target)
    }

    /// 改用 UTF-8（无 BOM）写回：原编码表示不了新输入的字符时，由用户确认后调用。
    func convertToUTF8() {
        encoding = .utf8
        hasBOM = false
    }

    // MARK: 新建

    /// 重置为空白新文档。
    func reset() {
        fileURL = nil
        text = ""
        savedSnapshot = ""
        encoding = .utf8
        hasBOM = false
        lineEnding = .lf
        fileModificationDate = nil
    }

    // MARK: 编码工具

    private struct Decoded {
        let text: String
        let encoding: String.Encoding
        let hasBOM: Bool
    }

    /// 解码优先级：UTF-8 BOM → UTF-8 → 系统编码检测回退。
    /// 解不出来就抛错，不用空串兜底——空串会显示成"干净的空文档"，随手一存就覆盖原文件。
    private static func decode(data: Data) throws -> Decoded {
        let utf8BOM: [UInt8] = [0xEF, 0xBB, 0xBF]
        if data.count >= 3, Array(data.prefix(3)) == utf8BOM {
            let body = data.subdata(in: 3..<data.count)
            guard let text = String(data: body, encoding: .utf8) else {
                throw MarkdownDocumentError.undecodable
            }
            return Decoded(text: text, encoding: .utf8, hasBOM: true)
        }
        if let text = String(data: data, encoding: .utf8) {
            return Decoded(text: text, encoding: .utf8, hasBOM: false)
        }
        // 回退：让系统猜测编码（返回 NSStringEncoding 原始值 UInt）；检测失败时用 ISO Latin-1 兜底。
        let guessed = NSString.stringEncoding(
            for: data, encodingOptions: nil, convertedString: nil, usedLossyConversion: nil
        )
        let resolved = (guessed != 0 ? String.Encoding(rawValue: guessed) : nil) ?? .isoLatin1
        guard let text = String(data: data, encoding: resolved) else {
            throw MarkdownDocumentError.undecodable
        }
        return Decoded(text: text, encoding: resolved, hasBOM: false)
    }

    /// 编码：还原行结束符，必要时加 UTF-8 BOM。
    /// 原编码表示不了的字符（如 Latin-1 文件里输入 emoji）抛 `.unencodable`，绝不写出空数据。
    private static func encode(
        text: String, encoding: String.Encoding, lineEnding: LineEnding, hasBOM: Bool
    ) throws -> Data {
        var s = text
        if lineEnding == .crlf {
            s = s.replacingOccurrences(of: "\n", with: "\r\n")
        }
        guard var body = s.data(using: encoding) else {
            throw MarkdownDocumentError.unencodable(encoding)
        }
        if hasBOM && encoding == .utf8 {
            body = Data([0xEF, 0xBB, 0xBF]) + body
        }
        return body
    }

    private static func detectLineEnding(in text: String) -> LineEnding {
        text.range(of: "\r\n") != nil ? .crlf : .lf
    }

    /// 规范化为 LF：先 \r\n → \n，再独立 \r → \n（兼容老 Mac CR）。
    private static func normalize(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }
}

enum MarkdownDocumentError: LocalizedError {
    case noTargetURL
    case undecodable
    case unencodable(String.Encoding)

    var errorDescription: String? {
        switch self {
        case .noTargetURL:
            return String(localized: "There is no file to save to.")
        case .undecodable:
            return String(localized: "The file’s text encoding could not be recognized.")
        case .unencodable(let encoding):
            return String(localized: "The file’s encoding (\(String.localizedName(of: encoding))) can’t represent some of the characters in this document.")
        }
    }
}

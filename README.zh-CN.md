# Renato Markdown

[English](README.md) | 简体中文

Renato Markdown 是一个小巧的 macOS 原生 Markdown 查看和编辑工具。适合只想打开一个 `.md` 文件，看看渲染效果、改几处、保存，而不想为此启动代码编辑器或笔记软件的人。

它和 R 语言的文档格式 R Markdown 没有关系。

![主窗口：大纲、编辑、预览三栏](docs/images/screenshot.zh-CN.png)

## 功能

**界面**

- 大纲、源码编辑、实时预览三栏。拖动分隔条可调宽度，不需要的栏可以隐藏，编辑栏和预览栏至少保留一个。
- 编辑栏和预览栏双向同步滚动。点击大纲里的标题，两栏一起跳转。
- 每个文件一个窗口，可以同时打开多个窗口。
- 浅色、深色或跟随系统，三栏文字统一缩放。

**预览**

- 标题、列表、表格、任务列表、删除线、引用、代码块和图片，支持相对路径和绝对路径的本地图片。
- 36 种语言的代码高亮（highlight.js）。鼠标移到代码块上会出现复制按钮。
- Mermaid 图表，离线渲染。
- 支持文档内的标题链接。网页链接用默认浏览器打开，指向本地 Markdown 文件的链接在新窗口打开。
- 内嵌 HTML 经过白名单过滤，页面的内容安全策略（CSP）会拦截文档自带的脚本。

**编辑和文件**

- 可以从菜单、拖拽、Finder 或最近文件列表（最多 10 个）打开文件。
- 查找同时作用于编辑栏和预览栏，并显示匹配数量。大纲只显示有匹配的章节。替换使用 macOS 标准查找条。
- 保存时保留原来的文字编码、UTF-8 BOM 和 LF 或 CRLF 换行符。原编码无法表示新内容时，先询问再转成 UTF-8。
- 能发现其他程序对文件的修改。没有未保存的改动时自动重新加载，否则先询问。
- 关闭、退出或替换文档前，会询问如何处理未保存的改动。

| 快捷键 | 操作 |
|---|---|
| ⌘N / ⌘O / ⌘S / ⌘W | 新建窗口 / 打开 / 保存 / 关闭窗口 |
| ⌘F | 查找 |
| ⌘G / ⇧⌘G | 下一个 / 上一个匹配 |
| ⌘E | 查找选中的文字 |
| ⌥⌘F | 替换 |
| ⌘+ / ⌘- / ⌘0 | 放大 / 缩小 / 实际大小 |

## 系统要求

- macOS 27.0 或更高版本
- 构建需要 Xcode 27 或更高版本
- 只在 Apple 芯片的 Mac 上使用过
- 界面支持英文和简体中文，跟随 macOS 的语言设置

## 从源码构建

不提供打包好的下载。

### 用 Xcode

1. 克隆本仓库，打开 `R-Markdown.xcodeproj`。Xcode 会从 GitHub 下载 Swift 依赖包。
2. 选中 `R-Markdown` target，打开 **Signing & Capabilities**。
3. **Team** 选你自己的，**Bundle Identifier** 改成你自己的，例如 `com.yourname.R-Markdown`。
4. 运行目标选 **My Mac**，然后运行。

不想改动工程文件的话，跳过第 3 步，在 `Config.xcconfig` 旁边新建 `Local.xcconfig`（Git 会忽略它）：

```
DEVELOPMENT_TEAM = 你的 Team ID
PRODUCT_BUNDLE_IDENTIFIER = com.yourname.R-Markdown
```

可以使用免费的 Apple 账号，Xcode 里显示为 Personal Team。Apple 对它的限制是最多 10 个 App ID，描述文件 7 天后过期，使用了描述文件的 App 到期后需要重新构建。详见 [Apple 的账号说明](https://developer.apple.com/support/compare-memberships/)。

### 用命令行，不需要 Apple 账号

```bash
xcodebuild build \
  -project R-Markdown.xcodeproj \
  -scheme R-Markdown \
  -configuration Release \
  -destination 'platform=macOS' \
  -derivedDataPath build \
  ARCHS=arm64 \
  CODE_SIGNING_ALLOWED=NO

codesign --force --deep --sign - "build/Build/Products/Release/Renato Markdown.app"
open "build/Build/Products/Release/Renato Markdown.app"
```

这样签名的 App 只适合在本机使用，没有经过公证。

### 默认用 Renato Markdown 打开 Markdown 文件

在 Finder 里选中一个 `.md` 文件，选择**文件 > 显示简介**，在**打开方式**里选 Renato Markdown，再点**全部更改**。

## API key 和费用

不需要。App 不使用任何在线服务或 API key。

## 数据去向

- 文档只保存在你的 Mac 上。App 没有账号、统计或同步功能。
- 如果文档里有网络图片，预览时会加载它们，图片所在的服务器会收到来自你 Mac 的请求。
- 外观、缩放、栏显示设置和最近文件的路径保存在 App 的本地偏好设置里。macOS 也可能保存窗口状态，用于恢复窗口。
- App 没有启用沙盒（App Sandbox），可以用你的用户权限读写文件，用途是打开和保存文档，以及显示文档引用的本地图片。

## 已知限制

- 不做标签页、文件浏览器、跨文件搜索、所见即所得编辑、双向链接、插件、云同步、PDF 导出、数学公式和 AI 功能。这是为了保持小巧而有意不做的。
- 直接写出的网址不会变成链接，请用 `[文字](https://example.com)` 或 `<https://example.com>`。
- 如果文件里混用了多种换行符，保存后会统一成一种。
- HTML 过滤只能尽力而为，打开来源不可信的文档时请留意。
- 滚动同步按内容块对齐，不精确到行。图片或图表加载时可能跳动。
- Markdown 源码和渲染后的文字不一致时，预览栏的查找高亮只是近似结果。匹配数量以源码为准。
- 没有自动化测试。

## 维护说明

这是个人项目，按现状提供。不保证回复 issue 或 pull request，也不保证持续更新。

## 许可证

[MIT](LICENSE) © 2026 Renato

App 打包了 highlight.js 11.13.0 和 Mermaid 13.0.0，并使用 swift-markdown 0.9.0 和 swift-cmark 0.9.0。它们的许可证见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

# Renato Markdown

English | [简体中文](README.zh-CN.md)

Renato Markdown is a small native macOS app for viewing and editing Markdown files. It is for people who want to open a `.md` file, see it rendered, make a few changes and save, without starting a full code editor or note-taking app.

It is not related to R Markdown, the document format for the R language.

![Main window with the outline, editor and preview](docs/images/screenshot.png)

## Features

**Layout**

- Three panes: outline, source editor and live preview. Drag the dividers to resize them, or hide panes you don't need. At least the editor or the preview stays visible.
- The editor and preview scroll together in both directions. Clicking a heading in the outline moves both.
- One window per file, with several windows open at once.
- Light, dark or system appearance, and text zoom for all three panes.

**Preview**

- Headings, lists, tables, task lists, strikethrough, block quotes, code blocks and images, including local images with relative or absolute paths.
- Syntax highlighting for 36 languages (highlight.js), and a copy button that appears when you point at a code block.
- Mermaid diagrams, rendered offline.
- Links to headings within the document. Web links open in your default browser, and links to local Markdown files open in a new window.
- Embedded HTML is filtered through an allowlist, and the page runs under a Content Security Policy that blocks scripts from the document.

**Editing and files**

- Open files from the menu, by drag and drop, from Finder, or from the recent files list (up to 10).
- Find across the editor and preview with a match count. The outline shows only the sections that contain a match. Replace uses the standard macOS find bar.
- Keeps the file's text encoding, UTF-8 BOM and LF or CRLF line endings when saving. If the original encoding cannot represent new text, the app asks before converting to UTF-8.
- Detects changes made by other apps. A file without unsaved edits reloads automatically; otherwise the app asks.
- Asks about unsaved changes before closing, quitting or replacing a document.

| Shortcut | Action |
|---|---|
| ⌘N / ⌘O / ⌘S / ⌘W | New window / open / save / close window |
| ⌘F | Find |
| ⌘G / ⇧⌘G | Next / previous match |
| ⌘E | Find the selected text |
| ⌥⌘F | Replace |
| ⌘+ / ⌘- / ⌘0 | Zoom in / zoom out / actual size |

## Requirements

- macOS 27.0 or later
- Xcode 27 or later, to build the app
- The app has only been used on Apple silicon
- The interface is in English and Simplified Chinese, and follows your macOS language settings

## Build from source

There is no prebuilt download.

### In Xcode

1. Clone this repository and open `R-Markdown.xcodeproj`. Xcode downloads the Swift packages from GitHub.
2. Select the `R-Markdown` target, then **Signing & Capabilities**.
3. Choose your own **Team** and change the **Bundle Identifier** to one of your own, such as `com.yourname.R-Markdown`.
4. Choose **My Mac** as the destination and run.

To keep your settings out of the project file, skip step 3 and create `Local.xcconfig` next to `Config.xcconfig` instead. Git ignores it.

```
DEVELOPMENT_TEAM = YOUR_TEAM_ID
PRODUCT_BUNDLE_IDENTIFIER = com.yourname.R-Markdown
```

You can use a free Apple Account, which Xcode shows as a Personal Team. Apple limits Personal Teams to 10 App IDs, and their provisioning profiles expire after 7 days, after which you need to rebuild an app that uses one. See [Apple's account overview](https://developer.apple.com/support/compare-memberships/).

### From the command line, without an Apple Account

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

This signs the app for local use only. It is not notarized.

### Open Markdown files with Renato Markdown by default

In Finder, select a `.md` file, choose **File > Get Info**, pick Renato Markdown under **Open with**, then click **Change All**.

## API keys and cost

None. The app does not use any online service or API key.

## Your data

- Your documents stay on your Mac. The app has no account, analytics or sync.
- If a document contains images from the web, the preview loads them, so the servers hosting those images receive a request from your Mac.
- Appearance, zoom, pane settings and the paths of recent files are stored in the app's local preferences. macOS may also save window state so that windows can be restored.
- App Sandbox is turned off, so the app can read and write files with your user account's permissions. It uses this to open and save documents and to show local images they refer to.

## Known limitations

- No tabs, file browser, search across files, WYSIWYG editing, backlinks, plugins, cloud sync, PDF export, math formulas or AI features. These are left out on purpose to keep the app small.
- Plain URLs are not turned into links. Use `[text](https://example.com)` or `<https://example.com>`.
- If a file mixes line endings, saving makes them consistent.
- HTML filtering is best effort. Take care with documents from sources you don't trust.
- Scroll sync matches blocks, not exact lines, and can jump while images or diagrams are loading.
- Find highlights in the preview are approximate where Markdown syntax and rendered text differ. The match count is based on the source.
- There are no automated tests.

## Maintenance

This is a personal project, provided as is. I may not reply to issues or pull requests, and I don't promise regular updates.

## License

[MIT](LICENSE) © 2026 Renato

The app bundles highlight.js 11.13.0 and Mermaid 13.0.0, and uses swift-markdown 0.9.0 and swift-cmark 0.9.0. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for their licenses.

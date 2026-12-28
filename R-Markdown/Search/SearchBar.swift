//
//  SearchBar.swift
//  R-Markdown
//
//  v1.4 统一搜索栏：窗口顶部横跨三栏。Return 下一个、⇧Return 上一个、Esc 关闭；
//  ⌘F / ⌘G / ⇧⌘G / ⌘E 由菜单命令经 FocusedValue 作用于 key window 的 SearchController。
//

import AppKit
import SwiftUI

struct SearchBar: View {

    @Bindable var search: SearchController

    @FocusState private var fieldFocused: Bool

    var body: some View {
        HStack(spacing: Spacing.searchBarItems) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Find in document", text: $search.query)
                .textFieldStyle(.plain)
                .focused($fieldFocused)
                .onSubmit { search.next() }
                .onKeyPress(.return, phases: .down) { press in
                    guard press.modifiers.contains(.shift) else { return .ignored }
                    search.previous()
                    return .handled
                }
                // Esc 关闭（onKeyPress 先于字段编辑器拿到按键）
                .onKeyPress(.escape) {
                    search.hide()
                    return .handled
                }
            Text(search.countLabel)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
            ControlGroup {
                Button { search.previous() } label: { Image(systemName: "chevron.up") }
                    .help("Previous match (⇧⌘G)")
                Button { search.next() } label: { Image(systemName: "chevron.down") }
                    .help("Next match (⌘G)")
            }
            .controlGroupStyle(.navigation)
            .fixedSize()
            .disabled(search.highlight.matches.isEmpty)
            Button("Done") { search.hide() }
                .controlSize(.small)
        }
        .padding(.horizontal, Layout.searchBarPaddingH)
        .padding(.vertical, Layout.searchBarPaddingV)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        // 刚插入视图树时还不在窗口里，同步设焦点无效，推迟一拍
        .onAppear { focusField() }
        .onChange(of: search.focusSerial) { _, _ in focusField() }
    }

    /// 聚焦输入框并全选（再按 ⌘F 时直接输入新词即可覆盖）。
    private func focusField() {
        DispatchQueue.main.async {
            fieldFocused = true
            DispatchQueue.main.async {
                NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
            }
        }
    }
}

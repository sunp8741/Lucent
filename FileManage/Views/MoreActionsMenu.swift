import SwiftUI

/// 工具栏末尾的「更多」菜单，集中放置常用文件操作与显示选项。
struct MoreActionsMenu: View {
    @Environment(AppState.self) private var app

    private var browser: BrowserModel { app.browser }
    private var selection: FileEntry? { browser.activeSelection }
    private var selectedDirectory: FileEntry? {
        guard let selection, selection.isBrowsableDirectory else { return nil }
        return selection
    }
    private var directory: URL {
        browser.activeDirectory ?? browser.rootURL ?? FileManager.default.homeDirectoryForCurrentUser
    }

    var body: some View {
        @Bindable var settings = app.settings

        Menu {
            Button("新建文件夹") {
                app.actions.createFolder(in: directory, in: browser)
            }

            Menu("新建文件") {
                ForEach(FileTemplate.allCases) { template in
                    Button(template.title) {
                        app.createFile(template: template, in: directory, targetBrowser: browser)
                    }
                }
            }

            Button("在新标签页中打开") {
                if let selectedDirectory {
                    app.createNewTab(url: selectedDirectory.url)
                }
            }
            .disabled(selectedDirectory == nil)

            Button("粘贴项目") {
                app.pasteIntoCurrentDirectory()
            }
            .disabled(!app.clipboard.hasCopiedFiles)

            Button("将项目移动到此处") {
                app.moveClipboardIntoCurrentDirectory()
            }
            .disabled(!app.clipboard.hasCopiedFiles)

            Button("将剪贴板内容粘贴为文件") {
                app.pasteClipboardAsFile(in: directory, targetBrowser: browser)
            }
            .disabled(!app.clipboard.canPasteAsFile)

            Divider()

            Button(app.settings.showInspector ? String(localized: "隐藏简介") : String(localized: "显示简介")) {
                app.toggleInspector()
            }

            Button(quickLookTitle) {
                if let selection { app.actions.preview(selection) }
            }
            .disabled(selection == nil)

            Button("刷新") {
                browser.reloadAll()
            }

            Divider()

            Menu("排序方式") {
                ForEach(FileSortKey.allCases, id: \.self) { key in
                    Toggle(key.title, isOn: Binding(
                        get: { browser.sortDescriptor.key == key },
                        set: { isOn in
                            guard isOn else { return }
                            browser.setSortKey(key)
                        }
                    ))
                }

                Divider()

                Toggle("降序排列", isOn: sortDescendingBinding)
            }

            Menu("查看显示选项") {
                Toggle("显示隐藏文件", isOn: $settings.showHiddenFiles)
                Toggle("显示文件扩展名", isOn: $settings.showFileExtensions)
                Toggle("列表交替行底色", isOn: $settings.showAlternatingRows)
                Divider()
                Toggle("显示路径栏", isOn: $settings.showPathBar)
                Toggle("显示状态栏", isOn: $settings.showStatusBar)
                Toggle("显示检查器", isOn: $settings.showInspector)
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .help("更多操作")
    }

    private var quickLookTitle: String {
        guard let selection else { return String(localized: "快速查看") }
        let name = selection.displayName(includingExtension: true)
        return String(localized: "快速查看“\(name)”")
    }

    private var sortDescendingBinding: Binding<Bool> {
        Binding(
            get: { !browser.sortDescriptor.ascending },
            set: { browser.setSortAscending(!$0) }
        )
    }
}

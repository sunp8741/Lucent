# 接管“在访达中显示”与可编辑路径栏 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 让第三方应用的“在访达中显示”转到 FileManage（设置可开关），并让底部路径栏点击空白后切换为可编辑输入框。

**Architecture:** 通过全局偏好 `NSFileViewer` 精确接管 reveal 请求，应用用自定义 Info.plist 声明 `public.folder` 类型并接收打开事件；路径栏在组件内维护编辑态，路径解析抽为纯函数以便测试。

**Tech Stack:** SwiftUI、AppKit（NSApplicationDelegate）、CoreServices（CFPreferences）、xcodebuild、swiftc 独立测试。

**Spec:** `docs/superpowers/specs/2026-10-31-finder-reveal-and-pathbar-design.md`

## Global Constraints

- Bundle ID：`dev.sunpeng.FileManage`。
- 部署目标 macOS 26.0，Swift 5.0，`CODE_SIGN_IDENTITY = "-"`，无沙盒。
- 只写 `NSFileViewer`，禁止修改 `public.folder` 的默认处理应用。
- 不引入第三方依赖；不新增构建系统。
- 测试为 `Tests/*.swift` 下的独立 `@main` 程序，用 `swiftc` 带依赖源文件编译后运行。

## Review Focus

- 路径栏点击面包屑按钮必须仍然导航，不能被父级点击手势改成进入编辑态。
- 输入不存在的路径回车时不能导航，也不能退出编辑态。
- 关闭开关时若当前 `NSFileViewer` 属于其他应用（如 QSpace），不得删除对方的设置。
- reveal 一个 `.app` 包时必须打开父目录并选中，而不是进入包内。
- 应用被 Finder/其他应用冷启动并带路径参数时，必须打开该路径而不是恢复上次位置。

---

### Task 1: Info.plist 迁移与文档类型声明

**Files:**
- Create: `FileManage/Info.plist`
- Modify: `FileManage.xcodeproj/project.pbxproj`（Debug 与 Release 两个 build configuration）

**Interfaces:**
- Produces: 应用 bundle 声明 `public.folder`、`public.volume` 文档类型，后续打开事件才可送达。

- [ ] **Step 1: 创建自定义 Info.plist**

在 `FileManage/Info.plist` 写入以下内容（保留原有自动生成键的等价项）：

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>$(DEVELOPMENT_LANGUAGE)</string>
	<key>CFBundleDisplayName</key>
	<string>文件管理器</string>
	<key>CFBundleExecutable</key>
	<string>$(EXECUTABLE_NAME)</string>
	<key>CFBundleIdentifier</key>
	<string>$(PRODUCT_BUNDLE_IDENTIFIER)</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>文件管理器</string>
	<key>CFBundlePackageType</key>
	<string>$(PRODUCT_BUNDLE_PACKAGE_TYPE)</string>
	<key>CFBundleShortVersionString</key>
	<string>$(MARKETING_VERSION)</string>
	<key>CFBundleVersion</key>
	<string>$(CURRENT_PROJECT_VERSION)</string>
	<key>LSApplicationCategoryType</key>
	<string>public.app-category.utilities</string>
	<key>LSMinimumSystemVersion</key>
	<string>$(MACOSX_DEPLOYMENT_TARGET)</string>
	<key>NSAppleEventsUsageDescription</key>
	<string>用于在“访达”中显示所选文件的简介。</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSHumanReadableCopyright</key>
	<string></string>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
	<key>CFBundleDocumentTypes</key>
	<array>
		<dict>
			<key>CFBundleTypeName</key>
			<string>Folder</string>
			<key>CFBundleTypeRole</key>
			<string>Viewer</string>
			<key>LSHandlerRank</key>
			<string>Alternate</string>
			<key>LSItemContentTypes</key>
			<array>
				<string>public.folder</string>
			</array>
		</dict>
		<dict>
			<key>CFBundleTypeName</key>
			<string>Volume</string>
			<key>CFBundleTypeRole</key>
			<string>Viewer</string>
			<key>LSHandlerRank</key>
			<string>Alternate</string>
			<key>LSItemContentTypes</key>
			<array>
				<string>public.volume</string>
			</array>
		</dict>
	</array>
</dict>
</plist>
```

- [ ] **Step 2: 切换工程到自定义 Info.plist**

在 `project.pbxproj` 的 Debug 与 Release 两个 target build configuration 中：

1. 把 `GENERATE_INFOPLIST_FILE = YES;` 改为 `GENERATE_INFOPLIST_FILE = NO;`
2. 在其后加 `INFOPLIST_FILE = FileManage/Info.plist;`
3. 删除这两个配置块中的全部 `INFOPLIST_KEY_*` 行（显示名、名称、分类、Apple Events 用途、版权），它们已迁移到 Info.plist。

- [ ] **Step 3: 构建并检查产物**

```bash
xcodebuild -project FileManage.xcodeproj -scheme FileManage -configuration Debug -derivedDataPath build build 2>&1 | tail -5
plutil -p build/Build/Products/Debug/FileManage.app/Contents/Info.plist | grep -A 6 CFBundleDocumentTypes
```

Expected: `BUILD SUCCEEDED`；输出包含 `public.folder`，且没有 `Multiple commands produce` 或 Info.plist 被复制为资源的警告。

- [ ] **Step 4: 提交**

```bash
git add FileManage/Info.plist FileManage.xcodeproj/project.pbxproj
git commit -m "build: declare folder document types via custom Info.plist"
```

---

### Task 2: FileRevealIntegration 全局偏好读写

**Files:**
- Create: `FileManage/Services/FileRevealIntegration.swift`
- Test: `Tests/FileRevealIntegrationTests.swift`

**Interfaces:**
- Produces:
  - `FileRevealIntegration.currentViewerBundleID(applicationID:) -> String?`
  - `FileRevealIntegration.setViewerBundleID(_:applicationID:)`
  - `FileRevealIntegration.isEnabled: Bool`
  - `FileRevealIntegration.setEnabled(_ enabled: Bool)`
  - `FileRevealIntegration.currentViewerName: String?`

- [ ] **Step 1: 写失败的测试**

创建 `Tests/FileRevealIntegrationTests.swift`：

```swift
import Foundation

@main
struct FileRevealIntegrationTests {
    static func main() {
        let domain = "dev.sunpeng.FileManage.Tests.\(UUID().uuidString)" as CFString
        defer { FileRevealIntegration.setViewerBundleID(nil, applicationID: domain) }

        assert(FileRevealIntegration.currentViewerBundleID(applicationID: domain) == nil,
               "Test domain should start empty")

        FileRevealIntegration.setViewerBundleID("com.example.alpha", applicationID: domain)
        assert(FileRevealIntegration.currentViewerBundleID(applicationID: domain) == "com.example.alpha",
               "Viewer bundle id should round-trip")

        FileRevealIntegration.setViewerBundleID(nil, applicationID: domain)
        assert(FileRevealIntegration.currentViewerBundleID(applicationID: domain) == nil,
               "Deleting the key should clear the viewer")

        print("FileRevealIntegrationTests passed")
    }
}
```

- [ ] **Step 2: 运行测试确认失败**

```bash
swiftc FileManage/Services/FileRevealIntegration.swift Tests/FileRevealIntegrationTests.swift -o /tmp/FileRevealIntegrationTests 2>&1 | tail -5
```

Expected: FAIL，提示 `cannot find 'FileRevealIntegration' in scope`。

- [ ] **Step 3: 实现 FileRevealIntegration**

`FileManage/Services/FileRevealIntegration.swift`：

```swift
import AppKit

enum FileRevealIntegration {
    private static let viewerKey = "NSFileViewer"

    static func currentViewerBundleID(
        applicationID: CFString = kCFPreferencesAnyApplication
    ) -> String? {
        guard let value = CFPreferencesCopyValue(
            viewerKey as CFString,
            applicationID,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) else { return nil }
        return value as? String
    }

    static func setViewerBundleID(
        _ bundleID: String?,
        applicationID: CFString = kCFPreferencesAnyApplication
    ) {
        CFPreferencesSetValue(
            viewerKey as CFString,
            bundleID.map { $0 as CFString },
            applicationID,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        CFPreferencesAppSynchronize(applicationID)
    }

    static var isEnabled: Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false }
        return currentViewerBundleID() == bundleID
    }

    /// 只在本应用占据该设置时清除，避免覆盖其他文件管理器（如 QSpace）的选择。
    static func setEnabled(_ enabled: Bool) {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        if enabled {
            setViewerBundleID(bundleID)
        } else if isEnabled {
            setViewerBundleID(nil)
        }
    }

    static var currentViewerName: String? {
        guard let bundleID = currentViewerBundleID() else { return nil }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return bundleID
        }
        return FileManager.default.displayName(atPath: url.path)
    }
}
```

- [ ] **Step 4: 运行测试确认通过**

```bash
swiftc FileManage/Services/FileRevealIntegration.swift Tests/FileRevealIntegrationTests.swift -o /tmp/FileRevealIntegrationTests && /tmp/FileRevealIntegrationTests
```

Expected: `FileRevealIntegrationTests passed`。

- [ ] **Step 5: 提交**

```bash
git add FileManage/Services/FileRevealIntegration.swift Tests/FileRevealIntegrationTests.swift
git commit -m "feat: add NSFileViewer integration for reveal in Finder"
```

---

### Task 3: 接收打开事件并导航

**Files:**
- Create: `FileManage/App/AppDelegate.swift`
- Modify: `FileManage/App/FileManageApp.swift`
- Modify: `FileManage/App/AppState.swift`
- Modify: `FileManage/Models/BrowserModel.swift`
- Test: `Tests/BrowserRevealTests.swift`

**Interfaces:**
- Consumes: 无（不依赖 Task 2 的代码）。
- Produces:
  - `BrowserModel.navigate(to:recordHistory:selecting:)`（新增 `selecting: URL? = nil`）
  - `BrowserModel.reveal(_ url: URL)`
  - `BrowserModel.static revealTarget(for: URL) -> (directory: URL, selecting: URL?)`
  - `AppState.handleExternalOpen(_ urls: [URL])`

- [ ] **Step 1: 写失败的测试**

创建 `Tests/BrowserRevealTests.swift`：

```swift
import Foundation

@main
struct BrowserRevealTests {
    static func main() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("BrowserRevealTests-\(UUID().uuidString)", isDirectory: true)
        let child = root.appendingPathComponent("Child", isDirectory: true)
        let file = root.appendingPathComponent("note.txt")
        try! fm.createDirectory(at: child, withIntermediateDirectories: true)
        fm.createFile(atPath: file.path, contents: Data())

        defer { try? fm.removeItem(at: root) }

        let fileTarget = BrowserModel.revealTarget(for: file)
        assert(fileTarget.directory.standardizedFileURL == root.standardizedFileURL,
               "Revealing a file should open its parent directory")
        assert(fileTarget.selecting?.standardizedFileURL == file.standardizedFileURL,
               "Revealing a file should select it")

        let dirTarget = BrowserModel.revealTarget(for: child)
        assert(dirTarget.directory.standardizedFileURL == child.standardizedFileURL,
               "Revealing a directory should enter it")
        assert(dirTarget.selecting == nil, "Revealing a directory should not select an entry")

        let missing = root.appendingPathComponent("missing.txt")
        let missingTarget = BrowserModel.revealTarget(for: missing)
        assert(missingTarget.directory.standardizedFileURL == root.standardizedFileURL,
               "Missing paths should fall back to the parent directory")

        let appPackage = root.appendingPathComponent("Fake.app", isDirectory: true)
        try! fm.createDirectory(at: appPackage.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let packageTarget = BrowserModel.revealTarget(for: appPackage)
        assert(packageTarget.directory.standardizedFileURL == root.standardizedFileURL,
               "Revealing an app package should open its parent directory")
        assert(packageTarget.selecting?.standardizedFileURL == appPackage.standardizedFileURL,
               "Revealing an app package should select the package")

        print("BrowserRevealTests passed")
    }
}
```

- [ ] **Step 2: 运行测试确认失败**

```bash
swiftc FileManage/Models/FileEntry.swift FileManage/Models/DirectoryLoader.swift FileManage/Models/BrowserModel.swift Tests/BrowserRevealTests.swift -o /tmp/BrowserRevealTests 2>&1 | tail -5
```

Expected: FAIL，提示 `type 'BrowserModel' has no member 'revealTarget'`。

- [ ] **Step 3: 实现 BrowserModel 的 reveal 支持**

在 `BrowserModel.swift` 中：

1. 给 `navigate` 增加 `selecting` 参数并传给 `load`：

```swift
func navigate(to url: URL, recordHistory: Bool = true, selecting: URL? = nil) {
    // ...原有实现不变...
    load(column, selecting: selecting)
}
```

2. 在 `navigate` 下方新增：

```swift
/// 解析“在访达中显示”的目标：目录进入，文件/包/不存在的路径打开父目录并选中。
static func revealTarget(for url: URL) -> (directory: URL, selecting: URL?) {
    let target = url.standardizedFileURL
    var isDirectory: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: target.path, isDirectory: &isDirectory)
    let isPackage = (try? target.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false

    if exists, isDirectory.boolValue, !isPackage {
        return (target, nil)
    }
    return (target.deletingLastPathComponent(), target)
}

func reveal(_ url: URL) {
    let target = Self.revealTarget(for: url)
    navigate(to: target.directory, selecting: target.selecting)
}
```

- [ ] **Step 4: 运行测试确认通过**

```bash
swiftc FileManage/Models/FileEntry.swift FileManage/Models/DirectoryLoader.swift FileManage/Models/BrowserModel.swift Tests/BrowserRevealTests.swift -o /tmp/BrowserRevealTests && /tmp/BrowserRevealTests
```

Expected: `BrowserRevealTests passed`。

- [ ] **Step 5: 接入 AppDelegate 与 AppState**

创建 `FileManage/App/AppDelegate.swift`：

```swift
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        AppState.shared.handleExternalOpen(urls)
    }
}
```

`FileManageApp.swift` 增加：

```swift
@NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
```

`AppState.swift` 增加：

```swift
/// 外部应用“在访达中显示/打开文件夹”时调用。
func handleExternalOpen(_ urls: [URL]) {
    guard let url = urls.first else { return }
    browser.reveal(url)
}
```

- [ ] **Step 6: 构建验证**

```bash
xcodebuild -project FileManage.xcodeproj -scheme FileManage -configuration Debug -derivedDataPath build build 2>&1 | tail -5
```

Expected: `BUILD SUCCEEDED`。

- [ ] **Step 7: 提交**

```bash
git add FileManage/App/AppDelegate.swift FileManage/App/FileManageApp.swift FileManage/App/AppState.swift FileManage/Models/BrowserModel.swift Tests/BrowserRevealTests.swift
git commit -m "feat: handle external open events and reveal items"
```

---

### Task 4: 设置页开关

**Files:**
- Modify: `FileManage/Views/SettingsView.swift:141-194`（`OpenCommandSettingsView`）

**Interfaces:**
- Consumes: `FileRevealIntegration.isEnabled`、`FileRevealIntegration.setEnabled(_:)`、`FileRevealIntegration.currentViewerName`（Task 2）。

- [ ] **Step 1: 在「打开方式」页顶部加入开关**

在 `OpenCommandSettingsView` 的 `VStack` 最前面插入：

```swift
GroupBox {
    VStack(alignment: .leading, spacing: 6) {
        Toggle("“在访达中显示”时使用文件管理器", isOn: $revealEnabled)
            .onChange(of: revealEnabled) { _, enabled in
                FileRevealIntegration.setEnabled(enabled)
                refreshRevealState()
            }

        Text(revealHint)
            .font(.caption)
            .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(6)
}
.padding(.horizontal, 16)
.padding(.top, 16)
```

并新增状态与辅助方法：

```swift
@State private var revealEnabled = false
@State private var currentViewerName: String?

private var revealHint: String {
    if let currentViewerName, !revealEnabled {
        return "当前由 \(currentViewerName) 接管。开启后改为文件管理器；只影响其他应用中的“在访达中显示”，不影响访达本身。已运行的应用需重启后生效。"
    }
    return "只影响其他应用中的“在访达中显示”，不影响访达本身。已运行的应用需重启后生效。"
}

private func refreshRevealState() {
    revealEnabled = FileRevealIntegration.isEnabled
    currentViewerName = FileRevealIntegration.currentViewerName
}
```

在根 `VStack` 上加 `.onAppear { refreshRevealState() }`。

- [ ] **Step 2: 构建验证**

```bash
xcodebuild -project FileManage.xcodeproj -scheme FileManage -configuration Debug -derivedDataPath build build 2>&1 | tail -5
```

Expected: `BUILD SUCCEEDED`。

- [ ] **Step 3: 提交**

```bash
git add FileManage/Views/SettingsView.swift
git commit -m "feat: add toggle for using FileManage to reveal in Finder"
```

---

### Task 5: 路径输入解析

**Files:**
- Create: `FileManage/Models/PathInputResolver.swift`
- Test: `Tests/PathInputResolverTests.swift`

**Interfaces:**
- Produces: `PathInputResolver.resolve(_ input: String) -> (url: URL, isDirectory: Bool, isPackage: Bool)?`

- [ ] **Step 1: 写失败的测试**

创建 `Tests/PathInputResolverTests.swift`：

```swift
import Foundation

@main
struct PathInputResolverTests {
    static func main() {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("PathInputResolverTests-\(UUID().uuidString)", isDirectory: true)
        let file = root.appendingPathComponent("a.txt")
        try! fm.createDirectory(at: root, withIntermediateDirectories: true)
        fm.createFile(atPath: file.path, contents: Data())
        defer { try? fm.removeItem(at: root) }

        let dir = PathInputResolver.resolve(root.path)
        assert(dir?.isDirectory == true, "Directory path should resolve as directory")
        assert(dir?.isPackage == false, "Plain directory is not a package")

        let fileResult = PathInputResolver.resolve(file.path)
        assert(fileResult?.isDirectory == false, "File path should resolve as file")

        assert(PathInputResolver.resolve("~/")?.url == fm.homeDirectoryForCurrentUser.standardizedFileURL,
               "Tilde should expand to home")

        assert(PathInputResolver.resolve("   ") == nil, "Blank input should not resolve")
        assert(PathInputResolver.resolve("/definitely/not/exists/\(UUID().uuidString)") == nil,
               "Missing path should not resolve")

        print("PathInputResolverTests passed")
    }
}
```

- [ ] **Step 2: 运行测试确认失败**

```bash
swiftc FileManage/Models/PathInputResolver.swift Tests/PathInputResolverTests.swift -o /tmp/PathInputResolverTests 2>&1 | tail -5
```

Expected: FAIL，提示文件不存在或 `cannot find 'PathInputResolver' in scope`。

- [ ] **Step 3: 实现 PathInputResolver**

`FileManage/Models/PathInputResolver.swift`：

```swift
import Foundation

enum PathInputResolver {
    /// 展开 `~` 并标准化；路径不存在时返回 nil。
    static func resolve(_ input: String) -> (url: URL, isDirectory: Bool, isPackage: Bool)? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let expanded = (trimmed as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL

        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return nil
        }
        let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
        return (url, isDirectory.boolValue, isPackage)
    }
}
```

- [ ] **Step 4: 运行测试确认通过**

```bash
swiftc FileManage/Models/PathInputResolver.swift Tests/PathInputResolverTests.swift -o /tmp/PathInputResolverTests && /tmp/PathInputResolverTests
```

Expected: `PathInputResolverTests passed`。

- [ ] **Step 5: 提交**

```bash
git add FileManage/Models/PathInputResolver.swift Tests/PathInputResolverTests.swift
git commit -m "feat: add path input resolver"
```

---

### Task 6: 路径栏编辑态

**Files:**
- Modify: `FileManage/Views/PathBar.swift`

**Interfaces:**
- Consumes: `PathInputResolver.resolve(_:)`（Task 5）。

- [ ] **Step 1: 加入编辑状态与输入框**

在 `PathBar` 中新增：

```swift
@State private var isEditing = false
@State private var draft = ""
@FocusState private var isFieldFocused: Bool
```

把 `body` 改为：

```swift
var body: some View {
    Group {
        if isEditing {
            TextField("路径", text: $draft)
                .textFieldStyle(.plain)
                .font(.caption)
                .focused($isFieldFocused)
                .onSubmit(commitEditing)
                .onExitCommand { cancelEditing() }
                .onChange(of: isFieldFocused) { _, focused in
                    if !focused { cancelEditing() }
                }
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            breadcrumbScroll
        }
    }
    .frame(height: 26)
    .background(.bar)
    .contentShape(Rectangle())
    .onTapGesture { beginEditing() }
    .onChange(of: url) { _, _ in cancelEditing() }
}
```

把现有的 `ScrollViewReader { ... }` 整段原样移入私有属性 `private var breadcrumbScroll: some View`，不加其他修改。

新增：

```swift
private func beginEditing() {
    guard !isEditing else { return }
    draft = url.path
    isEditing = true
    isFieldFocused = true
    DispatchQueue.main.async {
        NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
    }
}

private func commitEditing() {
    guard let resolved = PathInputResolver.resolve(draft) else { return }
    let directory = (resolved.isDirectory && !resolved.isPackage)
        ? resolved.url
        : resolved.url.deletingLastPathComponent()
    onNavigate(directory)
    cancelEditing()
}

private func cancelEditing() {
    isEditing = false
    isFieldFocused = false
    draft = ""
}
```

- [ ] **Step 2: 构建验证**

```bash
xcodebuild -project FileManage.xcodeproj -scheme FileManage -configuration Debug -derivedDataPath build build 2>&1 | tail -5
```

Expected: `BUILD SUCCEEDED`。

- [ ] **Step 3: 手动验证交互**

启动应用后逐项检查：

1. 点击面包屑文字仍能正常导航（不得进入编辑态）。
2. 点击右侧空白 → 整条变为输入框，且路径已全选。
3. ⌘C 后粘贴得到完整路径。
4. 输入 `~/Code/fileManage` 回车 → 跳转；按 Esc → 取消并恢复面包屑。
5. 输入不存在路径回车 → 仍停在编辑态。
6. 输入一个文件路径回车 → 打开其父目录。
7. 用侧边栏导航后，编辑态自动退出。

- [ ] **Step 4: 提交**

```bash
git add FileManage/Views/PathBar.swift
git commit -m "feat: make path bar editable from empty area"
```

---

### Task 7: 端到端验证与文档

**Files:**
- Modify: `README.md`

- [ ] **Step 1: 验证开关与 reveal**

```bash
defaults read -g NSFileViewer 2>&1
open -a "FileManage" .
```

在设置中开启开关后：

```bash
defaults read -g NSFileViewer
```

Expected: `dev.sunpeng.FileManage`。关闭开关后该键消失（或不再指向本应用）。

再用一个支持“在访达中显示”的应用（如 VS Code 文件右键 → Reveal in Finder）验证会转到 FileManage 并选中目标；同时确认访达中双击文件夹行为未变。

退出应用后，用带路径的冷启动验证打开事件被正确接收：

```bash
open -a "$(pwd)/build/Build/Products/Debug/FileManage.app" /Users/sunpeng/Code/fileManage/README.md
```

Expected: 应用启动后停在 `/Users/sunpeng/Code/fileManage` 并选中 `README.md`，而不是恢复上次位置。

- [ ] **Step 2: 完整构建 Debug 与 Release**

```bash
xcodebuild -project FileManage.xcodeproj -scheme FileManage -configuration Debug -derivedDataPath build build 2>&1 | tail -3
xcodebuild -project FileManage.xcodeproj -scheme FileManage -configuration Release -derivedDataPath build-release build 2>&1 | tail -3
```

Expected: 两次均为 `BUILD SUCCEEDED`。

- [ ] **Step 3: 更新 README**

在功能说明中补充两条：

- 设置 → 打开方式 → 可将其他应用的“在访达中显示”转到本应用（默认关闭，不影响访达自身）。
- 点击底部路径栏右侧空白可切换为可编辑地址栏，支持 `~` 与完整路径。

- [ ] **Step 4: 提交**

```bash
git add README.md
git commit -m "docs: describe reveal takeover and editable path bar"
```

# Lucent

<p align="center">
  <strong>一款用 SwiftUI 原生打造的 macOS 文件管理器，以 Liquid Glass 为设计基调。</strong>
</p>

<p align="center">
  <a href="README.md">English</a> · <a href="README_ZH.md">简体中文</a>
</p>

<p align="center">
  <a href="https://github.com/sunp8741/Lucent/releases"><img src="https://img.shields.io/github/v/release/sunp8741/Lucent?style=flat-square" alt="Release"></a>
  <a href="https://github.com/sunp8741/Lucent/actions/workflows/release.yml"><img src="https://img.shields.io/github/actions/workflow/status/sunp8741/Lucent/release.yml?style=flat-square&label=release%20build" alt="Release Build"></a>
  <img src="https://img.shields.io/badge/macOS-15.0%2B%20(macOS%2026%2B%20支持%20Liquid%20Glass)-000000?style=flat-square&logo=apple" alt="macOS 15.0+">
  <img src="https://img.shields.io/badge/架构-Apple%20Silicon%20%7C%20Intel-blue?style=flat-square" alt="Apple Silicon & Intel">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/sunp8741/Lucent?style=flat-square" alt="MIT License"></a>
</p>

![主界面](docs/screenshot-main.png)

> **说明：** **Lucent** 是本项目的开源品牌与 Release 发布名称。为保证既有偏好设置与 Bundle ID 的兼容性，底层 Xcode 工程与应用包名仍保留为 `FileManage.xcodeproj` / `FileManage.app`（`dev.sunpeng.FileManage`）。

---

## 核心功能

- **多标签页、多窗口与工作区**
  - 原生 macOS 分段式标签栏，每个标签页独立维护选中项、列展开深度与前进/后退历史；支持末位标签保护与自定义新标签页默认路径。
  - 支持同时打开多个独立窗口（`⌘N`）；关闭窗口不退出应用，可在 Dock 菜单或「文件 → 新建窗口」重新打开。
  - 支持将当前多标签布局保存为**工作区**（`⇧⌘S`），一键切换不同项目上下文。
- **双栏模式（`⌥⌘D`）**
  - 左右双栏并排浏览，各自独立记忆视图模式与排序规则；按 `Tab` 在左右两栏之间快速切换焦点。
- **四种视图模式（按目录独立记忆）**
  - **列表（`⌥⌘2`）**：名称 / 修改日期 / 大小 / 种类可点击排序、列宽可拖拽；文件夹支持三角就地展开，展开后的子项享有与普通行完全一致的操作能力（选中、复制、预览、拖拽、右键菜单）。
  - **图标（`⌥⌘1`）**：自适应网格，支持图片、PDF 等内容的 Quick Look 缩略图缓存。
  - **分栏（`⌥⌘3`）**：逐级展开的列视图，支持方向键快速导航。
  - **画廊（`⌥⌘4`）**：上方大预览区 + 下方缩略图胶片条。
  - 排序时文件夹始终置顶；进入过的目录会自动恢复上次使用的视图与排序方式。
- **快速跳转命令面板（`⌘K`）**
  - 模糊检索目录、标签页、工作区与常用命令，按 Frecency 频次排序；支持在设置中自定义呼出快捷键并自动检测冲突。
- **内置内容预览（`Space`）**
  - 零第三方依赖，完全基于系统原生框架实现：
    - **图片**、**PDF**（PDFKit 连续分页浏览）、**Word**（`doc`/`docx`/`rtf` 富文本与表格）、**Excel**（`xlsx`/`xlsm` 多工作表表格）、**纯文本与代码**（语法高亮 + JSON 自动格式化）、**文件夹信息**，其余格式自动回退至系统 Quick Look（`QLPreviewView`）。
- **压缩包浏览、压缩与解压缩**
  - 无需解压即可直接浏览压缩包内部目录结构。
  - 右键一键压缩为 `.zip`（重名自动递增编号）；支持解压 `zip`、`tar`、`tar.gz`、`tgz`、`tar.bz2`、`tbz2`、`tar.xz`。
- **双引擎搜索（`⌘F`）**
  - 独立搜索窗口，结合 Spotlight 索引与实时文件系统遍历，结果增量呈现。
  - 支持当前目录、当前工作区、全局、自定义文件夹四种范围；可按文件名与文本内容分别匹配，并按文件夹/图片/文档/音频/视频/压缩包/代码等种类过滤。
- **空间释放（磁盘占用分析与安全清理）**
  - 可视化磁盘存储概览与分类清理扫描（缓存、安装包、旧下载、重复文件、残留文件等），内置多重安全白名单、软链接/TOCTOU 防护以及撤销支持。
- **连接服务器（`⌘E`）**
  - 支持通过 Bonjour 自动发现局域网设备，直接挂载 **SMB**、**WebDAV** 与 **FTP** 文件服务器。
- **菜单栏常驻与最近文件**
  - 可选开启顶部菜单栏图标，随时通过弹窗快速访问最近文件与常用操作。
- **原生简介检查器（`⌘I`）与访达标签**
  - 右侧原生检查器面板展示文件元数据，并支持访达彩色标签圆点。
- **完整的文件操作与剪贴板增强**
  - 支持拷贝（`⌘C`）、剪切（`⌘X`）、粘贴（`⌘V`）、移动到此处（`⌥⌘V`）、**将剪贴板中的图片或文本直接粘贴保存为文件**、带冲突解决弹窗的后台传输队列、撤销（`⌘Z`）、行内重命名与批量重命名（查找替换/前后缀/序号编号实时预览）、复制副本、拷贝路径（`⌥⌘C`）、移到废纸篓（`⌘⌫`）、立即删除（`⌥⌘⌫`）、系统分享菜单、在终端打开，以及自定义外部打开命令（如 `code .`）。
- **实时监听（FSEvents）与高性能**
  - 实时监听所有打开标签页、双栏及列表中展开的子目录变更，外部文件变动自动同步刷新。
  - 后台线程读取目录、有界缓存与原生虚拟化列表，2 万项目录可流畅加载与滚动（性能测试报告见 [`docs/`](docs/)）。
- **高度可定制与中英双语界面**
  - 内置**简体中文**与**English**双语本地化，可在设置中一键切换语言。
  - 右键菜单项可显隐与拖拽排序；边栏项目与收藏夹自由管理；支持完全磁盘访问权限状态检查，以及接管其他应用的「在访达中显示」请求。
  - 面向 **macOS 26 Liquid Glass** 设计，同时在 **macOS 15 Sequoia** 上提供原生降级体验。

---

## 界面预览

| 双栏浏览模式（`⌥⌘D`） | 快速跳转命令面板（`⌘K`） |
| :---: | :---: |
| ![双栏模式](docs/screenshot-dual-pane.png) | ![命令面板](docs/screenshot-command-palette.png) |

| 空间释放（磁盘分析与安全清理） | 内置代码语法高亮预览（`Space`） |
| :---: | :---: |
| ![空间释放](docs/screenshot-release-space.png) | ![代码预览](docs/screenshot-preview.png) |

<details>
<summary>更多：新版侧边栏设置页</summary>
<br>

![设置界面](docs/screenshot-settings.png)

</details>

---

## 安装与运行方法

### 方式一：直接下载预编译版本（推荐）

前往 [GitHub Releases](https://github.com/sunp8741/Lucent/releases) 下载对应芯片架构的安装包：

| 架构 | 适用机型 | 发布产物 |
| --- | --- | --- |
| **ARM64** | Apple Silicon（M1 / M2 / M3 / M4 及更新） | `Lucent-<version>-arm64.dmg` / `Lucent-<version>-arm64.zip` |
| **x86_64** | Intel 芯片 Mac | `Lucent-<version>-x86_64.dmg` / `Lucent-<version>-x86_64.zip` |

可选：校验文件 SHA-256 哈希值：

```bash
shasum -a 256 -c SHA256SUMS.txt
```

> **首次启动 Gatekeeper 提示说明：** 开源发布包使用 ad-hoc 签名，未经过付费 Apple Developer 公证。若系统提示「“FileManage.app”已损坏，无法打开」或「无法验证开发者」，将 `FileManage.app` 拖入 `/Applications` 后，在终端执行一次以下命令移除隔离属性即可正常运行：
>
> ```bash
> xattr -cr /Applications/FileManage.app
> ```

### 方式二：使用 Xcode 编译运行

#### 环境要求

- **运行环境**：macOS 15.0（Sequoia）或更新版本（在 macOS 26+ 上自动启用 Liquid Glass 视觉效果）
- **编译环境**：Xcode 26 或更新版本（需要 macOS 26 SDK 编译 `#available(macOS 26, *)` 相关 API）

#### 运行步骤

1. 克隆仓库：
   ```bash
   git clone https://github.com/sunp8741/Lucent.git
   cd Lucent
   ```
2. 用 Xcode 打开 `FileManage.xcodeproj`。
3. 选择 `FileManage` scheme，按 `⌘R` 编译并运行。

*（工程采用 Xcode 文件系统同步组，在 `FileManage/` 下增删源码文件无需手动修改 `.pbxproj`。）*

### 方式三：使用命令行构建运行（`xcodebuild`）

```bash
git clone https://github.com/sunp8741/Lucent.git
cd Lucent

# 编译 Apple Silicon (arm64) Release 版本
xcodebuild -project FileManage.xcodeproj -scheme FileManage \
  -configuration Release -arch arm64 ONLY_ACTIVE_ARCH=NO \
  -derivedDataPath build CODE_SIGN_IDENTITY="-" build

# 或编译 Intel (x86_64) Release 版本
xcodebuild -project FileManage.xcodeproj -scheme FileManage \
  -configuration Release -arch x86_64 ONLY_ACTIVE_ARCH=NO \
  -derivedDataPath build CODE_SIGN_IDENTITY="-" build

# 启动应用
open build/Build/Products/Release/FileManage.app
```

---

## 快捷键一览

| 操作 | 快捷键 |
| --- | --- |
| 快速跳转命令面板 | `⌘K`（可在设置中自定义） |
| 新建窗口 | `⌘N` |
| 新建标签页 / 关闭标签页 | `⌘T` / `⌘W` |
| 上一个 / 下一个标签页 | `⇧⌘[` / `⇧⌘]` |
| 直达第 1 ~ 9 个标签页 | `⌘1` ~ `⌘9` |
| 保存当前工作区 | `⇧⌘S` |
| 开启 / 关闭双栏模式 | `⌥⌘D` |
| 双栏间切换焦点 | `Tab` |
| 图标 / 列表 / 分栏 / 画廊视图 | `⌥⌘1` / `⌥⌘2` / `⌥⌘3` / `⌥⌘4` |
| 后退 / 前进 / 上级目录 | `⌘[` / `⌘]` / `⌘↑` |
| 前往文件夹 / 编辑路径栏 | `⇧⌘G` / `⌘L` |
| 连接服务器 | `⌘E` |
| 主目录 / 桌面 / 文稿 / 下载 / 应用程序 | `⇧⌘H` / `⇧⌘D` / `⇧⌘O` / `⌥⌘L` / `⇧⌘A` |
| 刷新 / 显示隐藏文件 | `⌘R` / `⇧⌘.` |
| 搜索 | `⌘F` |
| 快速查看预览 | `Space` |
| 打开选中项 / 新建文件夹 | `⌘O`（或 `Return`）/ `⇧⌘N` |
| 显示 / 隐藏简介检查器 | `⌘I` |
| 拷贝 / 剪切 / 粘贴 / 全选 | `⌘C` / `⌘X` / `⌘V` / `⌘A` |
| 将剪贴板项目移动到此处 | `⌥⌘V` |
| 拷贝路径 | `⌥⌘C` |
| 撤销文件操作 | `⌘Z` |
| 移到废纸篓 / 立即删除 | `⌘⌫` / `⌥⌘⌫` |

---

## 权限说明

由于文件管理器需要遍历任意目录与挂载卷，应用未启用 App Sandbox：

- **文件与文件夹 / 完全磁盘访问权限**：首次访问桌面、文稿、下载等目录时系统会弹出授权提示；如需浏览系统受保护目录，请在「系统设置 → 隐私与安全性 → 完全磁盘访问权限」中授权（应用内「设置 → 通用」提供当前授权状态与快捷跳转入口）。
- **自动化权限（访达）**：仅在通过 AppleScript 调用访达「显示简介」时需要。
- **本地网络权限**：用于「连接服务器」中通过 Bonjour 发现局域网内的 SMB / WebDAV / FTP 服务。

---

## 目录结构

```text
.
├── FileManage/
│   ├── App/                 # 应用入口、全局状态、菜单命令、窗口与菜单栏控制器
│   ├── Models/              # 文件条目、目录加载器、浏览状态、标签页、设置、快捷键
│   ├── Services/            # 文件操作、传输引擎、预览、搜索、压缩包、空间清理、网络挂载
│   ├── Views/               # SwiftUI 视图（四视图模式、双栏、预览、检查器、设置等）
│   ├── Assets.xcassets/     # 应用图标与图形资源
│   ├── Localizable.xcstrings# 中英双语字符串目录
│   ├── en.lproj/            # 英文 InfoPlist 本地化
│   └── zh-Hans.lproj/       # 简体中文 InfoPlist 本地化
├── Tests/                   # 独立 Swift 单元测试套件
├── Benchmarks/              # 性能与内存基准测试工具及基线数据
├── docs/                    # 界面截图与性能分析报告
├── .github/workflows/       # GitHub Actions 自动构建与 ARM64/x86_64 Release 工作流
├── FileManage.xcodeproj/    # Xcode 工程文件
└── Info.plist               # 应用元信息与文档类型声明
```

---

## 已知限制

- 支持多选与拖入复制，跨应用任意拖拽移动文件仍有部分场景受限。
- 内置 Excel 预览会读取单元格值与文本重建表格，暂不还原单元格底色、合并单元格及自定义日期/货币格式。
- 内置 Word 预览保留基础排版与表格，复杂浮动对象和批注可能与原文档存在差异。
- 接管「在访达中显示」依赖全局 `NSFileViewer` 偏好，需重启已运行的第三方应用后生效；macOS 26.4+ 上部分应用可能不转发该请求。
- 请勿删除 `Info.plist` 中声明的 `public.data`（`AllFiles`）文档类型，否则微信等沙盒应用发起的 reveal 请求会被系统直接拒绝。
- 接管双击文件夹（修改 `public.folder` 的 `LSHandlers`）在现代 macOS 上会被系统忽略，故未提供该开关。

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。

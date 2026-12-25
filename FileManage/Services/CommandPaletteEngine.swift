import Foundation

/// 纯 Swift 快速跳转检索引擎：负责五类数据源聚合、前缀解析、收藏/高频去重、空输入智能分组与模糊排序。
enum CommandPaletteEngine {

    struct ParsedQuery: Equatable, Sendable {
        let effectiveCategory: CommandPaletteCategory
        let searchText: String
        let prefixMatched: Bool
    }

    /// 解析查询文本前缀：`>` 操作、`@` 标签、`#` 工作区、`*` 收藏。
    static func parseQuery(
        _ raw: String,
        selectedCategory: CommandPaletteCategory
    ) -> ParsedQuery {
        let trimmedLeading = raw.drop(while: { $0.isWhitespace })
        if let first = trimmedLeading.first {
            let mapped: CommandPaletteCategory? = switch first {
            case ">": .action
            case "@": .openTab
            case "#": .workspace
            case "*": .favorite
            default: nil
            }
            if let mapped {
                let remainder = trimmedLeading.dropFirst().trimmingCharacters(in: .whitespacesAndNewlines)
                return ParsedQuery(
                    effectiveCategory: mapped,
                    searchText: remainder,
                    prefixMatched: true
                )
            }
        }
        return ParsedQuery(
            effectiveCategory: selectedCategory,
            searchText: raw.trimmingCharacters(in: .whitespacesAndNewlines),
            prefixMatched: false
        )
    }

    /// 根据原始查询、选中分类与打开期快照生成分组结果。
    static func results(
        for rawQuery: String,
        category: CommandPaletteCategory,
        snapshot: CommandPaletteSnapshot,
        now: Date = .now
    ) -> [CommandPaletteSection] {
        let parsed = parseQuery(rawQuery, selectedCategory: category)
        if parsed.searchText.isEmpty {
            return emptyQuerySections(
                effectiveCategory: parsed.effectiveCategory,
                snapshot: snapshot,
                now: now
            )
        }
        return searchSections(
            searchText: parsed.searchText,
            effectiveCategory: parsed.effectiveCategory,
            snapshot: snapshot,
            now: now
        )
    }

    static func abbreviatePath(_ path: String, homePath: String) -> String {
        let standardized = URL(fileURLWithPath: path).standardizedFileURL.path
        let stdHome = URL(fileURLWithPath: homePath).standardizedFileURL.path
        if standardized == stdHome {
            return "~"
        }
        if standardized.hasPrefix(stdHome + "/") {
            return "~" + standardized.dropFirst(stdHome.count)
        }
        return standardized
    }

    // MARK: - Empty query (grouped default view)

    private static func emptyQuerySections(
        effectiveCategory: CommandPaletteCategory,
        snapshot: CommandPaletteSnapshot,
        now: Date
    ) -> [CommandPaletteSection] {
        switch effectiveCategory {
        case .all:
            var sections: [CommandPaletteSection] = []

            let tabs = Array(buildOpenTabItems(from: snapshot, preferNonActiveFirst: true).prefix(4))
            if !tabs.isEmpty {
                sections.append(CommandPaletteSection(
                    id: "section.openTab",
                    title: String(localized: "已打开标签"),
                    category: .openTab,
                    items: tabs
                ))
            }

            let favoriteByPath = Dictionary(
                snapshot.favorites.map { (standardize($0.path), $0) },
                uniquingKeysWith: { first, _ in first }
            )

            let frequent = Array(
                buildFrequentFolderItems(
                    from: snapshot,
                    now: now,
                    favoriteOverlayByPath: favoriteByPath
                ).prefix(6)
            )
            let shownFrequentPaths = Set(frequent.compactMap { item -> String? in
                if case .openFolder(let url) = item.payload { return url.standardizedFileURL.path }
                return nil
            })
            if !frequent.isEmpty {
                sections.append(CommandPaletteSection(
                    id: "section.frequentFolder",
                    title: String(localized: "高频目录"),
                    category: .frequentFolder,
                    items: frequent
                ))
            }

            let dedupedFavorites = Array(
                buildFavoriteItems(from: snapshot)
                    .filter { item in
                        if case .openFolder(let url) = item.payload {
                            return !shownFrequentPaths.contains(url.standardizedFileURL.path)
                        }
                        return true
                    }
                    .prefix(6)
            )
            if !dedupedFavorites.isEmpty {
                sections.append(CommandPaletteSection(
                    id: "section.favorite",
                    title: String(localized: "收藏"),
                    category: .favorite,
                    items: dedupedFavorites
                ))
            }

            let workspaces = Array(buildWorkspaceItems(from: snapshot).prefix(4))
            if !workspaces.isEmpty {
                sections.append(CommandPaletteSection(
                    id: "section.workspace",
                    title: String(localized: "工作区"),
                    category: .workspace,
                    items: workspaces
                ))
            }

            let featuredActions = buildFeaturedActions(from: snapshot)
            if !featuredActions.isEmpty {
                sections.append(CommandPaletteSection(
                    id: "section.action",
                    title: String(localized: "常用操作"),
                    category: .action,
                    items: featuredActions
                ))
            }

            return sections

        case .openTab:
            let items = buildOpenTabItems(from: snapshot, preferNonActiveFirst: true)
            return items.isEmpty ? [] : [CommandPaletteSection(
                id: "section.openTab",
                title: String(localized: "已打开标签"),
                category: .openTab,
                items: items
            )]

        case .frequentFolder:
            let items = buildFrequentFolderItems(from: snapshot, now: now, favoriteOverlayByPath: [:])
            return items.isEmpty ? [] : [CommandPaletteSection(
                id: "section.frequentFolder",
                title: String(localized: "高频目录"),
                category: .frequentFolder,
                items: items
            )]

        case .favorite:
            let items = buildFavoriteItems(from: snapshot)
            return items.isEmpty ? [] : [CommandPaletteSection(
                id: "section.favorite",
                title: String(localized: "收藏"),
                category: .favorite,
                items: items
            )]

        case .workspace:
            let items = buildWorkspaceItems(from: snapshot)
            return items.isEmpty ? [] : [CommandPaletteSection(
                id: "section.workspace",
                title: String(localized: "工作区"),
                category: .workspace,
                items: items
            )]

        case .action:
            let items = buildAllActionItems(from: snapshot)
            return items.isEmpty ? [] : [CommandPaletteSection(
                id: "section.action",
                title: String(localized: "常用操作"),
                category: .action,
                items: items
            )]
        }
    }

    // MARK: - Non-empty query (ranked flat search)

    private struct Candidate {
        let item: CommandPaletteItem
        let frecencyScore: Double
        let categoryPriority: Double
    }

    private static func searchSections(
        searchText: String,
        effectiveCategory: CommandPaletteCategory,
        snapshot: CommandPaletteSnapshot,
        now: Date
    ) -> [CommandPaletteSection] {
        let candidates = buildSearchCandidates(
            effectiveCategory: effectiveCategory,
            snapshot: snapshot,
            now: now
        )

        var matched: [CommandPaletteItem] = []
        matched.reserveCapacity(candidates.count)

        for candidate in candidates {
            guard var scoredItem = score(candidate: candidate, query: searchText) else {
                continue
            }
            let frecencyBoost = candidate.frecencyScore > 0
                ? min(60.0, log2(1.0 + candidate.frecencyScore) * 14.0)
                : 0.0
            let availabilityOffset = scoredItem.isAvailable ? 0.0 : -45.0
            scoredItem.sortScore += frecencyBoost + candidate.categoryPriority + availabilityOffset
            matched.append(scoredItem)
        }

        matched.sort { lhs, rhs in
            if lhs.sortScore != rhs.sortScore {
                return lhs.sortScore > rhs.sortScore
            }
            if lhs.title != rhs.title {
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
            return lhs.id < rhs.id
        }

        guard !matched.isEmpty else { return [] }
        return [
            CommandPaletteSection(
                id: "section.search",
                title: effectiveCategory == .all ? String(localized: "最佳匹配") : effectiveCategory.title,
                category: effectiveCategory,
                items: matched
            )
        ]
    }

    private static func buildSearchCandidates(
        effectiveCategory: CommandPaletteCategory,
        snapshot: CommandPaletteSnapshot,
        now: Date
    ) -> [Candidate] {
        let visitByPath = Dictionary(
            snapshot.directoryVisits.map { (standardize($0.path), $0) },
            uniquingKeysWith: { first, second in
                DirectoryVisitRecord.isHigherRanked(first, second, at: now) ? first : second
            }
        )

        var list: [Candidate] = []

        if effectiveCategory == .all || effectiveCategory == .openTab {
            for item in buildOpenTabItems(from: snapshot, preferNonActiveFirst: true) {
                list.append(Candidate(
                    item: item,
                    frecencyScore: 0,
                    categoryPriority: item.isActive ? 6.0 : 16.0
                ))
            }
        }

        var deduplicatedFavoritePaths: Set<String> = []
        if effectiveCategory == .all || effectiveCategory == .favorite {
            for item in buildFavoriteItems(from: snapshot) {
                var frecency: Double = 0
                if case .openFolder(let url) = item.payload {
                    let path = url.standardizedFileURL.path
                    if effectiveCategory == .all {
                        deduplicatedFavoritePaths.insert(path)
                    }
                    frecency = visitByPath[path]?.frecencyScore(at: now) ?? 0
                }
                list.append(Candidate(
                    item: item,
                    frecencyScore: frecency,
                    categoryPriority: 14.0
                ))
            }
        }

        if effectiveCategory == .all || effectiveCategory == .frequentFolder {
            for item in buildFrequentFolderItems(from: snapshot, now: now, favoriteOverlayByPath: [:]) {
                var frecency: Double = 0
                if case .openFolder(let url) = item.payload {
                    let path = url.standardizedFileURL.path
                    if effectiveCategory == .all, deduplicatedFavoritePaths.contains(path) {
                        continue
                    }
                    frecency = visitByPath[path]?.frecencyScore(at: now) ?? 0
                }
                list.append(Candidate(
                    item: item,
                    frecencyScore: frecency,
                    categoryPriority: 12.0
                ))
            }
        }

        if effectiveCategory == .all || effectiveCategory == .workspace {
            for item in buildWorkspaceItems(from: snapshot) {
                list.append(Candidate(
                    item: item,
                    frecencyScore: 0,
                    categoryPriority: 10.0
                ))
            }
        }

        if effectiveCategory == .all || effectiveCategory == .action {
            for item in buildAllActionItems(from: snapshot) {
                list.append(Candidate(
                    item: item,
                    frecencyScore: 0,
                    categoryPriority: 8.0
                ))
            }
        }

        return list
    }

    private static func score(candidate: Candidate, query: String) -> CommandPaletteItem? {
        var item = candidate.item
        let titleMatch = FuzzyMatcher.match(query: query, in: item.title)
        let subtitleMatch = FuzzyMatcher.match(query: query, in: item.subtitle)

        var bestKeywordScore: Double?
        for keyword in item.keywords {
            if let match = FuzzyMatcher.match(query: query, in: keyword) {
                let weighted = match.score * 0.78
                if bestKeywordScore == nil || weighted > bestKeywordScore! {
                    bestKeywordScore = weighted
                }
            }
        }

        // 跨字段组合匹配（如 "code views" 同时跨父路径与目录名，或 "双栏 dual"）
        let combined = item.subtitle.isEmpty ? item.title : "\(item.title) \(item.subtitle)"
        let combinedMatch = FuzzyMatcher.match(query: query, in: combined)

        var bestScore: Double?
        if let titleMatch {
            bestScore = titleMatch.score
        }
        if let subtitleMatch {
            let weighted = subtitleMatch.score * 0.72
            if bestScore == nil || weighted > bestScore! {
                bestScore = weighted
            }
        }
        if let bestKeywordScore {
            if bestScore == nil || bestKeywordScore > bestScore! {
                bestScore = bestKeywordScore
            }
        }
        if let combinedMatch {
            let weighted = combinedMatch.score * 0.76
            if bestScore == nil || weighted > bestScore! {
                bestScore = weighted
            }
        }

        guard let finalScore = bestScore else { return nil }

        // 高亮区间：优先使用整串匹配；若为多词跨字段命中，逐词收集各自在标题/副标题中的命中高亮。
        if let titleMatch {
            item.titleMatchedRanges = titleMatch.matchedRanges
        } else {
            item.titleMatchedRanges = tokenHighlightRanges(query: query, in: item.title)
        }
        if let subtitleMatch {
            item.subtitleMatchedRanges = subtitleMatch.matchedRanges
        } else {
            item.subtitleMatchedRanges = tokenHighlightRanges(query: query, in: item.subtitle)
        }

        item.sortScore = finalScore
        return item
    }

    private static func tokenHighlightRanges(query: String, in text: String) -> [Range<String.Index>] {
        let tokens = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard tokens.count > 1, !text.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        for token in tokens {
            if let match = FuzzyMatcher.match(query: token, in: text) {
                ranges.append(contentsOf: match.matchedRanges)
            }
        }
        guard !ranges.isEmpty else { return [] }
        let sorted = ranges.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = [sorted[0]]
        for range in sorted.dropFirst() {
            if let last = merged.last, range.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    // MARK: - Item builders

    private static func buildOpenTabItems(
        from snapshot: CommandPaletteSnapshot,
        preferNonActiveFirst: Bool
    ) -> [CommandPaletteItem] {
        let orderedTabs: [CommandPaletteSnapshot.OpenTabInfo]
        if preferNonActiveFirst {
            let inactive = snapshot.openTabs.filter { !$0.isActive }
            let active = snapshot.openTabs.filter { $0.isActive }
            orderedTabs = inactive + active
        } else {
            orderedTabs = snapshot.openTabs
        }

        return orderedTabs.map { tab in
            let abbreviated = abbreviatePath(tab.path, homePath: snapshot.homePath)
            let subtitle: String
            if tab.isDualPane {
                if let right = tab.secondaryTitle, !right.isEmpty {
                    subtitle = String(localized: "\(abbreviated) · 双栏 (\(right))")
                } else {
                    subtitle = String(localized: "\(abbreviated) · 双栏")
                }
            } else {
                subtitle = abbreviated
            }

            return CommandPaletteItem(
                id: "tab:\(tab.id.uuidString)",
                category: .openTab,
                title: tab.title,
                subtitle: subtitle,
                iconName: tab.isDualPane ? "rectangle.split.2x1" : tab.iconName,
                tint: .cyan,
                keywords: ["tab", "标签", "标签页", tab.path],
                shortcutHint: nil,
                badge: tab.isActive ? String(localized: "当前") : nil,
                isActive: tab.isActive,
                isAvailable: true,
                supportsOpenInNewTab: false,
                payload: .switchTab(tab.id)
            )
        }
    }

    private static func buildFrequentFolderItems(
        from snapshot: CommandPaletteSnapshot,
        now: Date,
        favoriteOverlayByPath: [String: FavoriteLocation]
    ) -> [CommandPaletteItem] {
        let sorted = snapshot.directoryVisits.sorted {
            DirectoryVisitRecord.isHigherRanked($0, $1, at: now)
        }

        return sorted.map { record in
            let standardized = standardize(record.path)
            let exists = snapshot.pathExists(standardized)
            let fav = favoriteOverlayByPath[standardized]
            let title: String
            if let fav, !fav.name.isEmpty {
                title = fav.name
            } else {
                title = folderTitle(for: standardized)
            }
            let subtitle = abbreviatePath(standardized, homePath: snapshot.homePath)

            let badge: String?
            if !exists {
                badge = String(localized: "路径不存在")
            } else if fav != nil {
                badge = String(localized: "收藏")
            } else if record.visitCount >= 2 {
                badge = String(localized: "\(record.visitCount) 次")
            } else {
                badge = nil
            }

            let isFavOverlay = (fav != nil)
            return CommandPaletteItem(
                id: "visit:\(standardized)",
                category: isFavOverlay ? .favorite : .frequentFolder,
                title: title,
                subtitle: subtitle,
                iconName: isFavOverlay ? "star.fill" : folderSymbol(for: standardized, homePath: snapshot.homePath),
                tint: exists ? (isFavOverlay ? .amber : .blue) : .secondary,
                keywords: ["folder", "dir", "目录", "历史", standardized],
                shortcutHint: nil,
                badge: badge,
                isAvailable: exists,
                supportsOpenInNewTab: true,
                payload: .openFolder(URL(fileURLWithPath: standardized, isDirectory: true))
            )
        }
    }

    private static func buildFavoriteItems(from snapshot: CommandPaletteSnapshot) -> [CommandPaletteItem] {
        snapshot.favorites.map { favorite in
            let standardized = standardize(favorite.path)
            let exists = snapshot.pathExists(standardized)
            let title = favorite.name.isEmpty ? folderTitle(for: standardized) : favorite.name
            let subtitle = abbreviatePath(standardized, homePath: snapshot.homePath)
            return CommandPaletteItem(
                id: "favorite:\(standardized)",
                category: .favorite,
                title: title,
                subtitle: subtitle,
                iconName: "star.fill",
                tint: exists ? .amber : .secondary,
                keywords: ["favorite", "star", "收藏", standardized],
                shortcutHint: nil,
                badge: exists ? String(localized: "收藏") : String(localized: "路径不存在"),
                isAvailable: exists,
                supportsOpenInNewTab: true,
                payload: .openFolder(URL(fileURLWithPath: standardized, isDirectory: true))
            )
        }
    }

    private static func buildWorkspaceItems(from snapshot: CommandPaletteSnapshot) -> [CommandPaletteItem] {
        snapshot.workspaces.map { preset in
            CommandPaletteItem(
                id: "workspace:\(preset.id.uuidString)",
                category: .workspace,
                title: preset.name,
                subtitle: String(localized: "\(preset.summaryText) · 替换当前标签"),
                iconName: "rectangle.stack.fill",
                tint: .purple,
                keywords: ["workspace", "preset", "工作区", "布局"],
                shortcutHint: nil,
                badge: nil,
                isAvailable: true,
                supportsOpenInNewTab: false,
                payload: .applyWorkspace(preset)
            )
        }
    }

    private static func buildFeaturedActions(from snapshot: CommandPaletteSnapshot) -> [CommandPaletteItem] {
        let featuredOrder: [CommandPaletteActionID] = [
            .newTab,
            .toggleDualPane,
            .focusSearch,
            .newFolder,
            .openInTerminal,
            .toggleHiddenFiles
        ]
        let allByID = Dictionary(
            buildAllActionItems(from: snapshot).compactMap { item -> (CommandPaletteActionID, CommandPaletteItem)? in
                if case .runAction(let id) = item.payload {
                    return (id, item)
                }
                return nil
            },
            uniquingKeysWith: { first, _ in first }
        )
        return featuredOrder.compactMap { allByID[$0] }
    }

    private static func buildAllActionItems(from snapshot: CommandPaletteSnapshot) -> [CommandPaletteItem] {
        let env = snapshot.environment

        return [
            actionItem(
                .newTab,
                title: String(localized: "新建标签页"),
                subtitle: String(localized: "在当前窗口新建一个浏览标签"),
                icon: "plus.square.on.square",
                shortcut: "⌘T",
                keywords: ["new tab", "xj", "tab", "新建", "标签页"]
            ),
            actionItem(
                .closeTab,
                title: String(localized: "关闭当前标签页"),
                subtitle: env.canCloseActiveTab ? String(localized: "关闭当前活动标签页") : String(localized: "仅剩一个标签页时不可关闭"),
                icon: "xmark.square",
                shortcut: "⌘W",
                keywords: ["close tab", "gb", "关闭", "标签页"],
                isAvailable: env.canCloseActiveTab
            ),
            actionItem(
                .toggleDualPane,
                title: env.isDualPane ? String(localized: "关闭双栏模式") : String(localized: "开启双栏模式"),
                subtitle: env.isDualPane ? String(localized: "切回单栏浏览") : String(localized: "左右并排浏览两个目录"),
                icon: env.isDualPane ? "rectangle.split.2x1.fill" : "rectangle.split.2x1",
                shortcut: "⌥⌘D",
                keywords: ["dual pane", "split", "shuanglan", "双栏", "分屏"]
            ),
            actionItem(
                .toggleHiddenFiles,
                title: env.showHiddenFiles ? String(localized: "隐藏隐藏文件") : String(localized: "显示隐藏文件"),
                subtitle: String(localized: "切换以点号开头的系统与配置文件可见性"),
                icon: env.showHiddenFiles ? "eye.slash" : "eye",
                shortcut: "⇧⌘.",
                keywords: ["hidden", "dotfile", "yincang", "隐藏文件"]
            ),
            actionItem(
                .newFolder,
                title: String(localized: "新建文件夹"),
                subtitle: String(localized: "在当前目录创建新的子文件夹"),
                icon: "folder.badge.plus",
                shortcut: "⇧⌘N",
                keywords: ["new folder", "mkdir", "xjwjj", "新建文件夹"]
            ),
            actionItem(
                .newTextFile,
                title: String(localized: "新建文本文件"),
                subtitle: String(localized: "在当前目录创建纯文本 (.txt) 文件"),
                icon: "doc.badge.plus",
                shortcut: nil,
                keywords: ["new file", "txt", "text", "plain", "新建", "文本文件"]
            ),
            actionItem(
                .newMarkdownFile,
                title: String(localized: "新建 Markdown 文件"),
                subtitle: String(localized: "在当前目录创建 Markdown (.md) 文档"),
                icon: "doc.richtext",
                shortcut: nil,
                keywords: ["new file", "md", "markdown", "新建", "文档"]
            ),
            actionItem(
                .viewModeIcons,
                title: String(localized: "切换为图标视图"),
                subtitle: env.currentViewMode == .icons ? String(localized: "当前已使用图标视图") : String(localized: "以网格缩略图浏览当前目录"),
                icon: ViewMode.icons.symbolName,
                shortcut: "⌥⌘1",
                keywords: ["view", "icon", "grid", "tubiao", "视图", "图标"],
                badge: env.currentViewMode == .icons ? String(localized: "当前") : nil,
                isActive: env.currentViewMode == .icons
            ),
            actionItem(
                .viewModeList,
                title: String(localized: "切换为列表视图"),
                subtitle: env.currentViewMode == .list ? String(localized: "当前已使用列表视图") : String(localized: "以多列详情表格浏览当前目录"),
                icon: ViewMode.list.symbolName,
                shortcut: "⌥⌘2",
                keywords: ["view", "list", "table", "liebiao", "视图", "列表"],
                badge: env.currentViewMode == .list ? String(localized: "当前") : nil,
                isActive: env.currentViewMode == .list
            ),
            actionItem(
                .viewModeColumns,
                title: String(localized: "切换为分栏视图"),
                subtitle: env.isDualPane
                    ? String(localized: "双栏模式下不可使用分栏视图")
                    : (env.currentViewMode == .columns ? String(localized: "当前已使用分栏视图") : String(localized: "以多级层级分栏浏览目录")),
                icon: ViewMode.columns.symbolName,
                shortcut: "⌥⌘3",
                keywords: ["view", "column", "miller", "fenlan", "视图", "分栏"],
                badge: env.currentViewMode == .columns ? String(localized: "当前") : (env.isDualPane ? String(localized: "双栏不可用") : nil),
                isActive: env.currentViewMode == .columns,
                isAvailable: !env.isDualPane
            ),
            actionItem(
                .viewModeGallery,
                title: String(localized: "切换为画廊视图"),
                subtitle: env.currentViewMode == .gallery ? String(localized: "当前已使用画廊视图") : String(localized: "以大图预览带横向胶片浏览"),
                icon: ViewMode.gallery.symbolName,
                shortcut: "⌥⌘4",
                keywords: ["view", "gallery", "hualang", "视图", "画廊"],
                badge: env.currentViewMode == .gallery ? String(localized: "当前") : nil,
                isActive: env.currentViewMode == .gallery
            ),
            actionItem(
                .focusSearch,
                title: String(localized: "聚焦搜索窗口"),
                subtitle: String(localized: "打开并聚焦全盘与当前目录搜索"),
                icon: "magnifyingglass",
                shortcut: "⌘F",
                keywords: ["search", "find", "sousuo", "搜索", "查找"]
            ),
            actionItem(
                .goToFolder,
                title: String(localized: "前往文件夹"),
                subtitle: String(localized: "输入完整或相对路径跳转目录"),
                icon: "arrow.right.circle",
                shortcut: "⇧⌘G",
                keywords: ["go to folder", "path", "cd", "qianwang", "前往文件夹", "路径"]
            ),
            actionItem(
                .editPathBar,
                title: String(localized: "编辑路径栏"),
                subtitle: String(localized: "聚焦底部地址栏并直接输入路径"),
                icon: "character.cursor.ibeam",
                shortcut: "⌘L",
                keywords: ["edit path", "location", "address", "lujing", "路径栏", "地址栏"]
            ),
            actionItem(
                .openInTerminal,
                title: String(localized: "在终端中打开当前目录"),
                subtitle: String(localized: "使用偏好设置中的默认终端打开当前路径"),
                icon: "terminal",
                shortcut: nil,
                keywords: ["terminal", "shell", "zsh", "iterm", "zhongduan", "终端"]
            ),
            actionItem(
                .saveWorkspace,
                title: String(localized: "保存当前布局为工作区"),
                subtitle: String(localized: "保存当前所有标签页与双栏状态为预设"),
                icon: "rectangle.stack.badge.plus",
                shortcut: "⇧⌘S",
                keywords: ["save workspace", "preset", "gongzuoqu", "保存工作区"]
            ),
            actionItem(
                .toggleInspector,
                title: env.showInspector ? String(localized: "隐藏简介检查器") : String(localized: "显示简介检查器"),
                subtitle: String(localized: "查看当前选中文件的详细属性与预览"),
                icon: env.showInspector ? "info.circle.fill" : "info.circle",
                shortcut: "⌘I",
                keywords: ["inspector", "info", "jianchaqi", "简介", "检查器"]
            ),
            actionItem(
                .togglePathBar,
                title: env.showPathBar ? String(localized: "隐藏路径栏") : String(localized: "显示路径栏"),
                subtitle: String(localized: "切换窗口底部层级路径面包屑"),
                icon: "point.topleft.down.curvedto.point.bottomright.up",
                shortcut: nil,
                keywords: ["path bar", "breadcrumb", "lujinglan", "路径栏"]
            ),
            actionItem(
                .toggleStatusBar,
                title: env.showStatusBar ? String(localized: "隐藏状态栏") : String(localized: "显示状态栏"),
                subtitle: String(localized: "切换底部项目计数与磁盘可用空间条"),
                icon: "rectangle.bottomthird.inset.filled",
                shortcut: nil,
                keywords: ["status bar", "zhuangtailan", "状态栏"]
            ),
            actionItem(
                .refresh,
                title: String(localized: "刷新当前目录"),
                subtitle: String(localized: "清除缓存并重新读取当前目录内容"),
                icon: "arrow.clockwise",
                shortcut: "⌘R",
                keywords: ["refresh", "reload", "shuaxin", "刷新"]
            ),
            actionItem(
                .openSettings,
                title: String(localized: "打开偏好设置"),
                subtitle: String(localized: "配置通用、外观、边栏、外部命令与快捷键"),
                icon: "gearshape",
                shortcut: "⌘,",
                keywords: ["settings", "preferences", "config", "shezhi", "偏好设置", "设置"]
            ),
            actionItem(
                .showOnboarding,
                title: String(localized: "新手引导"),
                subtitle: String(localized: "重新浏览 Lucent 特色亮点与交互指南"),
                icon: "sparkles",
                shortcut: nil,
                keywords: ["onboarding", "guide", "tour", "welcome", "tutorial", "help", "xinshou", "yindao", "新手引导", "引导", "教程"]
            )
        ]
    }

    private static func actionItem(
        _ id: CommandPaletteActionID,
        title: String,
        subtitle: String,
        icon: String,
        shortcut: String?,
        keywords: [String],
        badge: String? = nil,
        isActive: Bool = false,
        isAvailable: Bool = true
    ) -> CommandPaletteItem {
        CommandPaletteItem(
            id: "action:\(id.rawValue)",
            category: .action,
            title: title,
            subtitle: subtitle,
            iconName: icon,
            tint: isAvailable ? .indigo : .secondary,
            keywords: keywords,
            shortcutHint: shortcut,
            badge: badge,
            isActive: isActive,
            isAvailable: isAvailable,
            supportsOpenInNewTab: false,
            payload: .runAction(id)
        )
    }

    private static func standardize(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private static func folderTitle(for standardizedPath: String) -> String {
        if standardizedPath == "/" {
            return String(localized: "根目录")
        }
        let last = URL(fileURLWithPath: standardizedPath).lastPathComponent
        return last.isEmpty ? standardizedPath : last
    }

    private static func folderSymbol(for standardizedPath: String, homePath: String) -> String {
        if standardizedPath == homePath {
            return "house.fill"
        }
        if standardizedPath == "/" {
            return "internaldrive.fill"
        }
        if standardizedPath == homePath + "/Downloads" {
            return "arrow.down.circle.fill"
        }
        if standardizedPath == homePath + "/Desktop" {
            return "desktopcomputer"
        }
        if standardizedPath == homePath + "/Documents" {
            return "doc.text.fill"
        }
        return "folder.fill"
    }
}

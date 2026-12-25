import AppKit
import SwiftUI

/// 释放空间主页面：磁盘空间概览、扫描进度与分层分类卡片网格。
struct ReleaseSpaceView: View {
    @Environment(AppState.self) private var app
    let session: ReleaseSpaceSession

    @State private var isSafeReviewPresented = false
    @State private var showSkippedPopover = false

    private var isCancelledScan: Bool {
        !session.isScanning
            && !session.hasCompletedScan
            && session.scanProgress.wasCancelled
    }

    var body: some View {
        Group {
            if let categoryID = session.activeCategoryID {
                ReleaseSpaceCategoryDetailView(session: session, categoryID: categoryID)
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
            } else {
                overviewContent
                    .transition(.opacity)
            }
        }
        .animation(.snappy(duration: 0.2), value: session.activeCategoryID)
        .onAppear {
            session.startScanIfNeeded()
        }
        .sheet(isPresented: $isSafeReviewPresented) {
            SafeCleanupReviewSheet(session: session)
        }
    }

    private var overviewContent: some View {
        ScrollView {
            HStack {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 20) {
                    headerArea

                    if let feedback = session.lastFeedback {
                        feedbackBanner(feedback)
                    }

                    StorageOverviewCard(
                        overview: session.storageOverview,
                        reclaimableBytes: session.totalReclaimableBytes,
                        safeBytes: session.safeTotalBytes,
                        hasCompletedScan: session.hasCompletedScan,
                        isScanning: session.isScanning,
                        onReviewSafeCleanup: {
                            isSafeReviewPresented = true
                        },
                        onEmptyTrash: {
                            app.requestEmptyTrash()
                        }
                    )

                    scanProgressRow

                    if !session.safeResults.isEmpty {
                        safeTierSection
                    }

                    if !session.reviewResults.isEmpty {
                        reviewTierSection
                    }

                    if session.isScanning && session.safeResults.isEmpty && session.reviewResults.isEmpty {
                        scanningPlaceholderCard
                    } else if isCancelledScan && session.safeResults.isEmpty && session.reviewResults.isEmpty {
                        cancelledScanCard
                    } else if session.hasCompletedScan && !session.isScanning && session.safeResults.isEmpty && session.reviewResults.isEmpty {
                        allCleanEmptyCard
                    }

                    if session.hasCompletedScan && !session.emptyCheckedCategories.isEmpty
                        && (!session.safeResults.isEmpty || !session.reviewResults.isEmpty) {
                        emptyCheckedFooter
                    }
                }
                .frame(maxWidth: 1080, alignment: .leading)
                .padding(24)
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: - Top Header

    private var headerArea: some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("智能清理")
                    .font(.title.bold())

                Text("让你的 Mac 留有充足空间。在你看过之前不会移除任何内容，所有内容都会移到废纸篓，并且可以用“撤销”找回。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 16)

            rescanActionButton
        }
    }

    @ViewBuilder
    private var rescanActionButton: some View {
        let button = Button {
            if session.isScanning {
                session.cancelScan()
            } else {
                session.rescan()
            }
        } label: {
            HStack(spacing: 6) {
                if session.isScanning {
                    ProgressView()
                        .controlSize(.mini)
                    Text("停止查找")
                } else {
                    Image(systemName: "arrow.clockwise")
                    Text("重新查找")
                }
            }
            .font(.callout.weight(.medium))
        }
        .disabled(session.isCleaning)

        if #available(macOS 26, *) {
            button.buttonStyle(.glass)
        } else {
            button.buttonStyle(.bordered)
        }
    }

    // MARK: - Feedback Banner

    private func feedbackBanner(_ feedback: CleanupFeedbackNotice) -> some View {
        HStack(spacing: 10) {
            Image(systemName: feedback.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(feedback.isError ? Color.orange : Color.green)

            Text(feedback.message)
                .font(.callout)
                .foregroundStyle(.primary)

            Spacer(minLength: 8)

            if feedback.canUndo,
               let token = feedback.undoToken,
               app.undoHistory.lastActionID == token {
                Button("撤销") {
                    if app.undoHistory.undoIfTop(id: token) {
                        session.dismissFeedback()
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Button {
                session.dismissFeedback()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("关闭提示")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill((feedback.isError ? Color.orange : Color.green).opacity(0.1))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke((feedback.isError ? Color.orange : Color.green).opacity(0.25), lineWidth: 1)
        )
    }

    // MARK: - Scan Progress Row

    private var scanProgressRow: some View {
        let progress = session.scanProgress
        let elapsedText = String(format: "%.1f", progress.elapsedSeconds)

        return HStack(spacing: 12) {
            HStack(spacing: 8) {
                if session.isScanning {
                    ProgressView()
                        .controlSize(.mini)
                    let location = progress.currentLocationTitle.isEmpty ? String(localized: "存储位置") : progress.currentLocationTitle
                    Text("正在查找 \(location)… (\(progress.completedLocations)/\(progress.totalLocations))  用时 \(elapsedText) 秒")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else if session.hasCompletedScan {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                    Text("已在 \(progress.totalLocations) 个位置查找  用时 \(elapsedText) 秒")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else if isCancelledScan {
                    Image(systemName: "stop.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("已取消扫描")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("准备扫描可清理位置…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 12)

            if !session.allSkippedItems.isEmpty {
                Button {
                    showSkippedPopover.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "info.circle")
                        Text("已跳过 \(session.allSkippedItems.count) 项活跃或受保护项")
                            .monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showSkippedPopover, arrowEdge: .bottom) {
                    skippedItemsPopover
                }
            }

            thinProgressBar(
                fraction: session.isScanning
                    ? progress.fractionCompleted
                    : (session.hasCompletedScan ? 1.0 : 0.0),
                isActive: session.isScanning
            )
            .frame(width: 150, height: 3)
        }
        .padding(.horizontal, 4)
    }

    private func thinProgressBar(fraction: Double, isActive: Bool) -> some View {
        let clamped = min(1, max(0, fraction))
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                Capsule()
                    .fill(isActive ? Color.accentColor : Color.green.opacity(0.75))
                    .frame(width: proxy.size.width * clamped)
                    .animation(.easeInOut(duration: 0.2), value: clamped)
            }
        }
    }

    private var skippedItemsPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("已跳过的活跃或受保护项目")
                .font(.headline)
            Text("为避免破坏正在运行的进程或引发数据异常，以下缓存位置已自动跳过：")
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(session.allSkippedItems) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(item.name)
                                    .font(.caption.weight(.semibold))
                                Spacer()
                                Text(item.categoryID.title)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Text(item.reason)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text((item.path as NSString).abbreviatingWithTildeInPath)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
            }
            .frame(maxHeight: 240)
        }
        .padding(14)
        .frame(width: 360)
    }

    // MARK: - Category Sections

    private var safeTierSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SafetyTierBadge(tier: .safe)
                Text(formatByteCount(session.safeTotalBytes))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Button("审阅全部可放心清除项…") {
                    isSafeReviewPresented = true
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.green)
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 230, maximum: 360), spacing: 14)],
                spacing: 14
            ) {
                ForEach(session.safeResults) { result in
                    CleanupCategoryCard(result: result) {
                        session.openCategory(result.categoryID)
                    }
                }
            }
        }
    }

    private var reviewTierSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SafetyTierBadge(tier: .review)
                Text(formatByteCount(session.reviewTotalBytes))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
            }

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 195, maximum: 280), spacing: 14)],
                spacing: 14
            ) {
                ForEach(session.reviewResults) { result in
                    CleanupCategoryCard(result: result) {
                        session.openCategory(result.categoryID)
                    }
                }
            }
        }
    }

    // MARK: - Empty & Placeholder States

    private var scanningPlaceholderCard: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
            Text("正在扫描常用缓存、构建产物与可清理位置…")
                .font(.headline)
            Text("发现的可清理分类卡片将实时显示在这里")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var cancelledScanCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "stop.circle")
                .font(.system(size: 32))
                .foregroundStyle(.secondary)
            Text("已停止扫描")
                .font(.headline)
            Text("你可以随时重新查找可清理项目")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button {
                session.rescan()
            } label: {
                Label("重新查找", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 40)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var allCleanEmptyCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "sparkles")
                .font(.system(size: 34))
                .foregroundStyle(.green)
            Text("你的 Mac 空间很干净，暂未发现可清理项")
                .font(.headline)
            Text("已检查全部 \(session.scanProgress.totalLocations) 个位置")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var emptyCheckedFooter: some View {
        let names = ListFormatter.localizedString(byJoining: session.emptyCheckedCategories.map(\.title))
        return HStack(spacing: 6) {
            Image(systemName: "checkmark")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
            Text("其余 \(session.emptyCheckedCategories.count) 个位置已检查，未发现多余文件（\(names)）")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(.top, 4)
        .help(names)
    }
}

// MARK: - Shared Category Card & Badges

struct CleanupCategoryCard: View {
    let result: CleanupCategoryResult
    let onOpen: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onOpen) {
            VStack(spacing: 12) {
                FolderCategoryBadge(
                    accent: result.categoryID.accent,
                    symbolName: result.categoryID.symbolName,
                    compact: false
                )
                .padding(.top, 4)

                VStack(spacing: 4) {
                    Text(result.categoryID.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Text(result.dynamicSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .frame(minHeight: 30, alignment: .top)
                }

                Spacer(minLength: 2)

                HStack(alignment: .center, spacing: 8) {
                    Text(formatByteCount(result.totalBytes))
                        .font(.title3.bold())
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    SafetyTierBadge(tier: result.categoryID.tier)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 184, alignment: .top)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(
                        isHovered ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.08),
                        lineWidth: isHovered ? 1.25 : 1
                    )
            )
            .shadow(
                color: .black.opacity(isHovered ? 0.1 : 0.04),
                radius: isHovered ? 10 : 6,
                x: 0,
                y: isHovered ? 4 : 2
            )
            .scaleEffect(isHovered ? 1.01 : 1.0)
            .animation(.snappy(duration: 0.16), value: isHovered)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

struct SafetyTierBadge: View {
    let tier: CleanupSafetyTier

    private var tintColor: Color {
        switch tier {
        case .safe: .green
        case .review: .orange
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: tier.badgeSymbolName)
                .font(.caption2.weight(.semibold))
            Text(tier.title)
                .font(.caption2.weight(.medium))
        }
        .foregroundStyle(tintColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(
            Capsule()
                .fill(tintColor.opacity(0.12))
        )
        .overlay(
            Capsule()
                .stroke(tintColor.opacity(0.24), lineWidth: 1)
        )
    }
}

struct FolderCategoryBadge: View {
    let accent: CleanupCategoryAccent
    let symbolName: String
    let compact: Bool

    private var baseColor: Color {
        switch accent {
        case .teal: .teal
        case .blue: .blue
        case .cyan: .cyan
        case .indigo: .indigo
        case .pink: .pink
        case .gray: Color(nsColor: .systemGray)
        case .purple: .purple
        case .orange: .orange
        }
    }

    var body: some View {
        let width: CGFloat = compact ? 38 : 66
        let height: CGFloat = compact ? 29 : 50
        let tabWidth: CGFloat = compact ? 15 : 26
        let tabHeight: CGFloat = compact ? 7 : 11
        let radius: CGFloat = compact ? 7 : 11
        let iconSize: CGFloat = compact ? 13 : 21

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: compact ? 3.5 : 5, style: .continuous)
                .fill(baseColor.opacity(0.72))
                .frame(width: tabWidth, height: tabHeight)
                .offset(x: 1, y: 0)

            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            baseColor.opacity(0.86),
                            baseColor
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .stroke(Color.white.opacity(0.22), lineWidth: 0.75)
                )
                .frame(width: width, height: height - (compact ? 3 : 5))
                .offset(y: compact ? 3 : 5)

            Image(systemName: symbolName)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(.white.opacity(0.95))
                .frame(width: width, height: height - (compact ? 3 : 5))
                .offset(y: compact ? 3 : 5)
        }
        .frame(width: width, height: height)
        .shadow(color: baseColor.opacity(0.24), radius: compact ? 3 : 6, x: 0, y: compact ? 1 : 3)
    }
}

// MARK: - Safe Cleanup Review Sheet

private struct SafeCleanupReviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let session: ReleaseSpaceSession

    private var selectedSafeItems: [CleanupItem] {
        session.allSelectedSafeItems()
    }

    private var selectedSafeBytes: Int64 {
        session.allSelectedSafeBytes()
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(minWidth: 640, minHeight: 480)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text("查看可放心清除项目")
                        .font(.title3.bold())
                    SafetyTierBadge(tier: .safe)
                }
                Text("勾选要移到废纸篓的项目。所有内容都会先移入废纸篓，可通过“撤销”找回。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            if !session.safeResults.isEmpty {
                HStack(spacing: 8) {
                    Button("全选") {
                        session.selectAllSafeItems()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("取消全选") {
                        for result in session.safeResults {
                            session.deselectAll(in: result.categoryID)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(18)
    }

    @ViewBuilder
    private var content: some View {
        if session.safeResults.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 32))
                    .foregroundStyle(.green)
                Text("暂无“可放心清除”类别的项目")
                    .font(.headline)
                if !session.reviewResults.isEmpty {
                    Text("当前可清理项均位于“由你决定”分类中，请回到主界面进入对应卡片单独查看确认。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(session.safeResults) { result in
                        categorySection(result)
                    }
                }
                .padding(18)
            }
        }
    }

    private func categorySection(_ result: CleanupCategoryResult) -> some View {
        let selectedInCategory = session.selectedItems(in: result.categoryID)
        let allSelected = !result.items.isEmpty && selectedInCategory.count == result.items.count
        let selectedBytesInCat = session.selectedBytes(in: result.categoryID)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    if allSelected {
                        session.deselectAll(in: result.categoryID)
                    } else {
                        session.selectAll(in: result.categoryID)
                    }
                } label: {
                    Image(systemName: allSelected
                        ? "checkmark.square.fill"
                        : (selectedInCategory.isEmpty ? "square" : "minus.square.fill")
                    )
                    .foregroundStyle(selectedInCategory.isEmpty ? Color.secondary : Color.accentColor)
                }
                .buttonStyle(.plain)

                Text(result.categoryID.title)
                    .font(.headline)

                Text("\(selectedInCategory.count)/\(result.items.count) 项")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                Spacer()

                Text(verbatim: "\(formatByteCount(selectedBytesInCat)) / \(formatByteCount(result.totalBytes))")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, 2)

            VStack(spacing: 1) {
                ForEach(result.items) { item in
                    let isSelected = session.isSelected(item)
                    HStack(spacing: 10) {
                        Button {
                            session.toggleSelection(item)
                        } label: {
                            Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                        }
                        .buttonStyle(.plain)

                        Image(nsImage: IconProvider.icon(for: item.url))
                            .resizable()
                            .frame(width: 20, height: 20)

                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.name)
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(item.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 8)

                        Text(formatByteCount(item.sizeBytes))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        session.toggleSelection(item)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            Text("已选 \(selectedSafeItems.count) 项 · 共 \(formatByteCount(selectedSafeBytes))")
                .font(.callout.weight(.semibold))
                .monospacedDigit()

            Spacer()

            Button("取消") {
                dismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button(role: .destructive) {
                session.moveSelectedSafeItemsToTrash()
                dismiss()
            } label: {
                Label("将已选项目移到废纸篓", systemImage: "trash")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(selectedSafeItems.isEmpty || session.isCleaning)
        }
        .padding(16)
    }
}

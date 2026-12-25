import SwiftUI

/// 磁盘空间总览卡片：展示可用容量、分段占用进度条、可释放高光标记、图例与操作胶囊。
struct StorageOverviewCard: View {
    let overview: DiskStorageOverview
    let reclaimableBytes: Int64
    let safeBytes: Int64
    let hasCompletedScan: Bool
    let isScanning: Bool
    let onReviewSafeCleanup: () -> Void
    let onEmptyTrash: () -> Void

    private var hasValidTotal: Bool {
        overview.totalBytes > 0
    }

    private var trashText: String {
        overview.trashIsApproximate
            ? String(localized: "约 \(formatByteCount(overview.trashBytes))")
            : formatByteCount(overview.trashBytes)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            capacityHeader
            storageBarSection
            if !overview.segments.isEmpty {
                legendSection
            }
            summaryCapsulesRow
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.05), radius: 10, x: 0, y: 3)
    }

    // MARK: - Header

    private var capacityHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(hasValidTotal ? formatByteCount(overview.availableBytes) : "--")
                .font(.system(size: 30, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(.primary)

            if hasValidTotal {
                Text("可用，\(overview.volumeName) 共 \(formatByteCount(overview.totalBytes)) · 已用 \(formatByteCount(overview.usedBytes))")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            } else {
                Text("正在读取磁盘容量…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: - Segmented Bar

    private var storageBarSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { proxy in
                let totalWidth = max(0, proxy.size.width)
                let usedSegments = overview.segments.filter { $0.kind != .available && $0.bytes > 0 }
                let segmentWidths = computeSegmentWidths(segments: usedSegments, totalWidth: totalWidth)
                let reclaimableWidth = computeReclaimableWidth(totalWidth: totalWidth)

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.08))

                    HStack(spacing: 1) {
                        ForEach(Array(zip(usedSegments, segmentWidths)), id: \.0.id) { segment, width in
                            Rectangle()
                                .fill(segment.kind.tintColor)
                                .frame(width: width)
                        }
                        Spacer(minLength: 0)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                    if reclaimableWidth > 0 {
                        reclaimableOverlay(width: reclaimableWidth)
                            .transition(.opacity)
                    }
                }
            }
            .frame(height: 20)
            .animation(.easeInOut(duration: 0.25), value: reclaimableBytes)

            if hasValidTotal && reclaimableBytes > 0 {
                reclaimableCalloutRow
                    .transition(.opacity)
            }
        }
    }

    private func reclaimableOverlay(width: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.green.opacity(0.82))

            DiagonalStripePattern()
                .stroke(Color.white.opacity(0.32), lineWidth: 1.5)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .stroke(Color.green, lineWidth: 1)
        }
        .frame(width: width, height: 20)
    }

    private var reclaimableCalloutRow: some View {
        GeometryReader { proxy in
            let totalWidth = max(0, proxy.size.width)
            let spanWidth = computeReclaimableWidth(totalWidth: totalWidth)
            let tickX = max(12, min(totalWidth - 12, spanWidth / 2))

            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(Color.green)
                    .frame(width: 1.5, height: 7)
                    .offset(x: tickX - 0.75, y: 0)

                HStack(spacing: 4) {
                    Text("可清除这么多")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.green)
                }
                .offset(x: max(0, min(totalWidth - 96, tickX - 28)), y: 8)
            }
        }
        .frame(height: 24)
    }

    private func computeSegmentWidths(segments: [StorageSegment], totalWidth: CGFloat) -> [CGFloat] {
        guard totalWidth > 0, overview.totalBytes > 0, !segments.isEmpty else {
            return segments.map { _ in 0 }
        }
        let spacingTotal = CGFloat(max(0, segments.count - 1)) * 1
        let usableWidth = max(0, totalWidth - spacingTotal)
        let totalBytes = Double(overview.totalBytes)

        var rawWidths = segments.map { segment -> CGFloat in
            let proportional = usableWidth * CGFloat(Double(segment.bytes) / totalBytes)
            return max(3, proportional)
        }
        let sum = rawWidths.reduce(0, +)
        if sum > usableWidth, sum > 0 {
            let scale = usableWidth / sum
            rawWidths = rawWidths.map { $0 * scale }
        }
        return rawWidths
    }

    private func computeReclaimableWidth(totalWidth: CGFloat) -> CGFloat {
        guard totalWidth > 0, overview.totalBytes > 0, reclaimableBytes > 0 else { return 0 }
        let ratio = CGFloat(Double(reclaimableBytes) / Double(overview.totalBytes))
        return min(totalWidth, max(12, totalWidth * ratio))
    }

    // MARK: - Legend

    private var legendSection: some View {
        OverviewFlowLayout(horizontalSpacing: 16, verticalSpacing: 6) {
            ForEach(overview.segments) { segment in
                HStack(spacing: 6) {
                    Circle()
                        .fill(segment.kind.legendDotColor)
                        .frame(width: 7, height: 7)

                    Text(segment.kind.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Text(segment.isApproximate
                        ? String(localized: "约 \(formatByteCount(segment.bytes))")
                        : formatByteCount(segment.bytes)
                    )
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.primary)
                }
            }
        }
    }

    // MARK: - Bottom Capsules

    private var summaryCapsulesRow: some View {
        OverviewFlowLayout(horizontalSpacing: 10, verticalSpacing: 8) {
            reclaimableCapsule
            trashCapsule
            if !overview.hasFullDiskAccess {
                fullDiskAccessCapsule
            }
        }
    }

    @ViewBuilder
    private var reclaimableCapsule: some View {
        if reclaimableBytes > 0 {
            if safeBytes > 0 {
                Button(action: onReviewSafeCleanup) {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption.weight(.semibold))
                        Text("约可释放 \(formatByteCount(reclaimableBytes))")
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                        Divider()
                            .frame(height: 11)
                        Text("审阅可放心清除 \(formatByteCount(safeBytes))")
                            .font(.caption.weight(.medium))
                            .monospacedDigit()
                    }
                    .foregroundStyle(Color.green)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        Capsule()
                            .fill(Color.green.opacity(0.12))
                    )
                    .overlay(
                        Capsule()
                            .stroke(Color.green.opacity(0.28), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .help("查看并确认可放心清除的项目")
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(Color.orange)
                    Text("约可释放 \(formatByteCount(reclaimableBytes))")
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Divider()
                        .frame(height: 11)
                    Text("仅“由你决定”项，请进入卡片查看")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(Color.orange.opacity(0.1))
                )
                .overlay(
                    Capsule()
                        .stroke(Color.orange.opacity(0.24), lineWidth: 1)
                )
            }
        } else if isScanning {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text("正在评估可释放空间…")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(Color.primary.opacity(0.05))
            )
            .overlay(
                Capsule()
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
        } else if hasCompletedScan {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.caption)
                    .foregroundStyle(.green)
                Text("暂未发现可释放空间")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(Color.primary.opacity(0.05))
            )
            .overlay(
                Capsule()
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }

    private var trashCapsule: some View {
        let needsPermission = overview.trashBytes == 0 && overview.trashIsApproximate

        return HStack(spacing: 8) {
            Circle()
                .fill(needsPermission ? Color.orange : Color.pink)
                .frame(width: 7, height: 7)

            if needsPermission {
                Text("废纸篓大小待授权")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if overview.trashBytes > 0 {
                Text("废纸篓中有 \(trashText)")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            } else {
                Text("废纸篓已清空")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()
                .frame(height: 11)

            if needsPermission {
                Button("前往授权") {
                    FullDiskAccess.openSystemSettings()
                }
                .buttonStyle(.plain)
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.orange)
                .help("打开“系统设置 > 隐私与安全性 > 完全磁盘访问权限”")
            } else {
                Button("清倒废纸篓", action: onEmptyTrash)
                    .buttonStyle(.plain)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(overview.trashBytes > 0 ? Color.pink : Color.secondary.opacity(0.5))
                    .disabled(overview.trashBytes <= 0)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            Capsule()
                .fill(Color.primary.opacity(0.05))
        )
        .overlay(
            Capsule()
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var fullDiskAccessCapsule: some View {
        Button {
            FullDiskAccess.openSystemSettings()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "lock.shield")
                    .font(.caption)
                Text("授予完全磁盘访问权限以完整扫描")
                    .font(.caption.weight(.medium))
            }
            .foregroundStyle(Color.orange)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(Color.orange.opacity(0.12))
            )
            .overlay(
                Capsule()
                    .stroke(Color.orange.opacity(0.28), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .help("打开“系统设置 > 隐私与安全性 > 完全磁盘访问权限”")
    }
}

// MARK: - Helpers

private extension StorageSegmentKind {
    var tintColor: Color {
        switch self {
        case .userFiles: .indigo
        case .apps: .blue
        case .macOSSystem: .teal
        case .snapshotsAndSystemData: .orange
        case .trash: .pink
        case .available: Color.primary.opacity(0.08)
        }
    }

    var legendDotColor: Color {
        switch self {
        case .available: Color.secondary.opacity(0.38)
        default: tintColor
        }
    }
}

private struct DiagonalStripePattern: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let spacing: CGFloat = 6
        let height = rect.height
        var x: CGFloat = -height
        while x < rect.width + height {
            path.move(to: CGPoint(x: x, y: height))
            path.addLine(to: CGPoint(x: x + height, y: 0))
            x += spacing
        }
        return path
    }
}

private struct OverviewFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 12
    var verticalSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0, currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, currentX + size.width)
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }

        return CGSize(width: usedWidth, height: currentY + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX, currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(size)
            )
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

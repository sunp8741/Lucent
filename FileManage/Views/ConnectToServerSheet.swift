import AppKit
import SwiftUI

/// 仿 macOS 访达的「连接服务器」弹窗（⌘E）：支持 SMB、WebDAV 与 FTP（只读）。
struct ConnectToServerSheet: View {
    let settings: AppSettings

    @State private var viewModel: ConnectToServerViewModel
    @State private var discovery = NetworkDiscoveryService()
    @FocusState private var isAddressFocused: Bool
    @FocusState private var isFavoritesFocused: Bool

    init(
        settings: AppSettings,
        onDidConnect: @escaping (ConnectMountOutcome) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.settings = settings
        self._viewModel = State(
            initialValue: ConnectToServerViewModel(
                settings: settings,
                onDidConnect: onDidConnect,
                onDismiss: onDismiss
            )
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("连接服务器")
                .font(.headline)

            addressInputRow

            feedbackRow

            favoritesSection

            bottomActionBar
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            viewModel.prepareOnAppear()
            focusAndSelectAllAddress()
        }
        .onDisappear {
            viewModel.cancelActiveMountIfNeeded()
            discovery.stop()
        }
    }

    // MARK: - Address Input

    private var addressInputRow: some View {
        HStack(spacing: 4) {
            TextField("smb://192.168.1.10/共享名", text: $viewModel.inputAddress)
                .textFieldStyle(.roundedBorder)
                .focused($isAddressFocused)
                .disabled(viewModel.isConnecting)
                .onSubmit {
                    if viewModel.canConnect {
                        viewModel.connect()
                    }
                }
                .onChange(of: viewModel.inputAddress) { _, _ in
                    viewModel.clearError()
                }

            Menu {
                if settings.recentServers.isEmpty {
                    Button("无最近连接记录") {}
                        .disabled(true)
                } else {
                    ForEach(settings.recentServers) { recent in
                        Button(recent.address) {
                            viewModel.inputAddress = recent.address
                            viewModel.clearError()
                            focusAndSelectAllAddress()
                        }
                    }
                    Divider()
                    Button("清除最近使用的服务器") {
                        viewModel.clearRecentServers()
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 22)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 26, height: 24)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.75)
            )
            .disabled(viewModel.isConnecting)
            .help("最近使用的服务器")
        }
    }

    // MARK: - Feedback Row

    @ViewBuilder
    private var feedbackRow: some View {
        if viewModel.isConnecting {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("正在连接到服务器…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 16)
        } else if let errorMessage = viewModel.errorMessage {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 16)
        } else if viewModel.showsFTPReadOnlyHint {
            HStack(spacing: 6) {
                Image(systemName: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("FTP 在 macOS 上以只读方式挂载，支持浏览与下载。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 16)
        }
    }

    // MARK: - Favorites Section

    private var favoritesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("个人收藏服务器：")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            Group {
                if settings.favoriteServers.isEmpty {
                    VStack(spacing: 4) {
                        Text("暂无个人收藏服务器")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Text("输入地址后点击下方“+”即可添加到收藏。")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(settings.favoriteServers.enumerated()), id: \.element.id) { index, bookmark in
                                    favoriteRow(bookmark, index: index)
                                        .id(bookmark.id)
                                }
                            }
                        }
                        .onChange(of: viewModel.selectedFavoriteID) { _, newID in
                            guard let newID else { return }
                            proxy.scrollTo(newID)
                        }
                    }
                }
            }
            .frame(height: 148)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(
                        isFavoritesFocused ? Color.accentColor.opacity(0.65) : Color(nsColor: .separatorColor),
                        lineWidth: isFavoritesFocused ? 1.2 : 0.75
                    )
            )
            .focusable()
            .focusEffectDisabled()
            .focused($isFavoritesFocused)
            .onKeyPress(.upArrow) {
                moveFavoriteSelection(offset: -1)
            }
            .onKeyPress(.downArrow) {
                moveFavoriteSelection(offset: 1)
            }
            .onKeyPress(.delete) {
                guard viewModel.selectedFavoriteID != nil, !viewModel.isConnecting else { return .ignored }
                viewModel.removeSelectedFavorite()
                return .handled
            }
            .onKeyPress(.deleteForward) {
                guard viewModel.selectedFavoriteID != nil, !viewModel.isConnecting else { return .ignored }
                viewModel.removeSelectedFavorite()
                return .handled
            }
        .onKeyPress(.return) {
            guard !viewModel.isConnecting else { return .ignored }
            if let selectedID = viewModel.selectedFavoriteID,
               let bookmark = settings.favoriteServers.first(where: { $0.id == selectedID }) {
                viewModel.selectFavorite(bookmark)
                viewModel.connect(address: bookmark.address)
                return .handled
            }
            guard viewModel.canConnect else { return .ignored }
            viewModel.connect()
            return .handled
        }
        }
    }

    private func favoriteRow(_ bookmark: ServerBookmark, index: Int) -> some View {
        let isSelected = viewModel.selectedFavoriteID == bookmark.id
        let zebraColor = index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.035)
        let rowBackground = isSelected ? Color.accentColor : zebraColor

        return HStack(spacing: 8) {
            Text(bookmark.address)
                .font(.callout)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(rowBackground)
        .contentShape(Rectangle())
        .simultaneousGesture(
            TapGesture(count: 2).onEnded {
                guard !viewModel.isConnecting else { return }
                viewModel.selectFavorite(bookmark)
                viewModel.connect(address: bookmark.address)
            }
        )
        .simultaneousGesture(
            TapGesture(count: 1).onEnded {
                guard !viewModel.isConnecting else { return }
                viewModel.selectFavorite(bookmark)
                isFavoritesFocused = true
            }
        )
    }

    // MARK: - Bottom Bar

    private var bottomActionBar: some View {
        HStack(spacing: 10) {
            favoriteControlGroup

            Button {
                viewModel.isHelpPopoverPresented.toggle()
            } label: {
                Image(systemName: "questionmark")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.bordered)
            .clipShape(Circle())
            .help("查看支持的服务器协议与格式示例")
            .popover(isPresented: $viewModel.isHelpPopoverPresented, arrowEdge: .bottom) {
                helpPopoverContent
            }

            Spacer(minLength: 12)

            Button("浏览") {
                viewModel.isBrowsePopoverPresented.toggle()
            }
            .disabled(viewModel.isConnecting)
            .popover(isPresented: $viewModel.isBrowsePopoverPresented, arrowEdge: .bottom) {
                browsePopoverContent
            }

            Button("取消") {
                viewModel.cancelOrDismiss()
            }
            .keyboardShortcut(.cancelAction)

            Button("连接") {
                viewModel.connect()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!viewModel.canConnect)
        }
    }

    private var favoriteControlGroup: some View {
        let selectedBookmark = settings.favoriteServers.first { $0.id == viewModel.selectedFavoriteID }

        return HStack(spacing: 0) {
            Button {
                viewModel.addCurrentAddressToFavorites()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 26, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isConnecting || !viewModel.canAddCurrentToFavorites)
            .help("将当前地址添加到个人收藏")

            Divider()
                .frame(height: 14)

            Button {
                viewModel.removeSelectedFavorite()
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 26, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isConnecting || viewModel.selectedFavoriteID == nil)
            .help("移除所选收藏服务器")

            Divider()
                .frame(height: 14)

            Menu {
                Button("将当前地址添加到个人收藏") {
                    viewModel.addCurrentAddressToFavorites()
                }
                .disabled(viewModel.isConnecting || !viewModel.canAddCurrentToFavorites)

                Button("移除所选收藏服务器") {
                    viewModel.removeSelectedFavorite()
                }
                .disabled(viewModel.isConnecting || viewModel.selectedFavoriteID == nil)

                Button("拷贝所选服务器地址") {
                    guard let address = selectedBookmark?.address else { return }
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(address, forType: .string)
                }
                .disabled(selectedBookmark == nil)

                Divider()

                Button("清除最近使用的服务器") {
                    viewModel.clearRecentServers()
                }
                .disabled(settings.recentServers.isEmpty)

                Button("清空个人收藏服务器") {
                    viewModel.clearFavorites()
                }
                .disabled(settings.favoriteServers.isEmpty)
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 10, weight: .semibold))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                }
                .frame(width: 30, height: 22)
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .frame(width: 30, height: 22)
            .help("更多服务器操作")
        }
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.75)
        )
    }

    // MARK: - Help Popover

    private var helpPopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("支持的协议与地址格式")
                .font(.headline)

            helpRow(
                protocolTitle: "SMB",
                badgeColor: .blue,
                example: String(localized: "smb://192.168.1.10/共享名  或  smb://nas.local"),
                note: String(localized: "读写挂载（兼容 cifs://）。省略共享名时由系统弹出共享选择窗。")
            )

            helpRow(
                protocolTitle: "WebDAV",
                badgeColor: .purple,
                example: String(localized: "https://dav.example.com/路径"),
                note: String(localized: "读写挂载，支持 http://、https://、webdav://、dav://、webdavs://、davs://。")
            )

            helpRow(
                protocolTitle: "FTP",
                badgeColor: .orange,
                example: "ftp://192.168.1.20",
                note: String(localized: "macOS 原生只读挂载，支持浏览与下载。")
            )

            Divider()

            Text("出于安全考虑，收藏与最近记录会自动剥离内嵌密码；认证与记忆密码统一交由系统钥匙串管理。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 340)
    }

    private func helpRow(protocolTitle: String, badgeColor: Color, example: String, note: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                protocolBadge(protocolTitle, color: badgeColor)
                Text(example)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            Text(note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Browse Popover

    private var browsePopoverContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("局域网服务器")
                    .font(.headline)
                if discovery.isScanning {
                    ProgressView()
                        .controlSize(.small)
                }
                Spacer(minLength: 0)
                Button {
                    discovery.restart()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.borderless)
                .help("重新扫描局域网服务器")
            }

            Divider()

            if let errorMessage = discovery.statusErrorMessage, discovery.servers.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.title2)
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if discovery.servers.isEmpty {
                VStack(spacing: 6) {
                    Text(discovery.isScanning ? String(localized: "正在搜索局域网内的服务器…") : String(localized: "暂未发现可用服务器"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text("自动扫描 SMB、WebDAV 和 FTP 服务（Bonjour）。")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                if let errorMessage = discovery.statusErrorMessage {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.orange.opacity(0.12))
                    )
                }
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(discovery.servers) { server in
                            discoveredServerRow(server)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 340, height: 260)
        .onAppear {
            discovery.start()
        }
        .onDisappear {
            discovery.stop()
        }
    }

    private func discoveredServerRow(_ server: DiscoveredServer) -> some View {
        let badgeColor: Color = switch server.protocolType {
        case .smb: .blue
        case .webdav: .purple
        case .ftp: .orange
        }
        let subtitle: String = {
            if let address = server.resolvedAddress { return address }
            return server.isResolving ? String(localized: "正在解析地址…") : String(localized: "未能解析地址")
        }()
        let isHighlighted = server.resolvedAddress != nil && viewModel.inputAddress == server.resolvedAddress

        return HStack(spacing: 8) {
            HStack(spacing: 8) {
                protocolBadge(server.protocolType.displayName, color: badgeColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(server.name)
                        .font(.callout)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
            }
            .contentShape(Rectangle())
            .simultaneousGesture(
                TapGesture(count: 2).onEnded {
                    guard !viewModel.isConnecting, let address = server.resolvedAddress else { return }
                    viewModel.inputAddress = address
                    viewModel.clearError()
                    viewModel.isBrowsePopoverPresented = false
                    viewModel.connect(address: address)
                }
            )
            .simultaneousGesture(
                TapGesture(count: 1).onEnded {
                    guard !viewModel.isConnecting, let address = server.resolvedAddress else { return }
                    viewModel.inputAddress = address
                    viewModel.clearError()
                }
            )

            if server.isResolving {
                ProgressView()
                    .controlSize(.mini)
            } else if let address = server.resolvedAddress {
                Button("连接") {
                    guard !viewModel.isConnecting else { return }
                    viewModel.inputAddress = address
                    viewModel.clearError()
                    viewModel.isBrowsePopoverPresented = false
                    viewModel.connect(address: address)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(viewModel.isConnecting)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHighlighted ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04))
        )
        .opacity(server.resolvedAddress == nil ? 0.65 : 1.0)
    }

    private func protocolBadge(_ title: String, color: Color) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }

    // MARK: - Helpers

    private func moveFavoriteSelection(offset: Int) -> KeyPress.Result {
        let items = settings.favoriteServers
        guard !items.isEmpty, !viewModel.isConnecting else { return .ignored }
        let targetIndex: Int
        if let currentID = viewModel.selectedFavoriteID,
           let currentIndex = items.firstIndex(where: { $0.id == currentID }) {
            targetIndex = min(max(0, currentIndex + offset), items.count - 1)
        } else {
            targetIndex = offset > 0 ? 0 : items.count - 1
        }
        viewModel.selectFavorite(items[targetIndex])
        return .handled
    }

    private func focusAndSelectAllAddress() {
        isAddressFocused = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
        }
    }
}

import SwiftUI

struct PurchasedView: View {
    @EnvironmentObject private var service: IPAToolService

    var onOpenAccounts: () -> Void = {}
    var onOpenDownloads: () -> Void = {}

    enum FilterOption: String, CaseIterable, Identifiable {
        case all
        case iphone
        case ipad
        case delisted

        var id: String { rawValue }
    }

    enum SortOption: String, CaseIterable, Identifiable {
        case newest = "Mới mua nhất"
        case oldest = "Cũ nhất"
        case name = "Tên A–Z"
        case size = "Dung lượng"

        var id: String { rawValue }
    }

    @State private var searchText: String = ""
    @State private var selectedFilter: FilterOption = .all
    @State private var sortOrder: SortOption = .newest
    @State private var isSelectionMode: Bool = false
    @State private var selectedAppIDs: Set<Int64> = []

    private var activeAccount: AppleAccount? {
        service.selectedAccount
    }

    private var cachedData: CachedOwnedApps? {
        guard let acc = activeAccount else { return nil }
        return service.ownedAppsByAccount[acc.id]
    }

    private var allApps: [AppItem] {
        cachedData?.apps ?? []
    }

    private var delistedCount: Int {
        allApps.filter { $0.isRemovedFromStore }.count
    }

    private var filteredApps: [AppItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = allApps.filter { app in
            let matchesFilter: Bool
            switch selectedFilter {
            case .all:
                matchesFilter = true
            case .iphone:
                matchesFilter = app.platforms?.contains("iphone") ?? true
            case .ipad:
                matchesFilter = app.platforms?.contains("ipad") ?? false
            case .delisted:
                matchesFilter = app.isRemovedFromStore
            }
            guard matchesFilter else { return false }
            guard !query.isEmpty else { return true }
            return app.name.localizedCaseInsensitiveContains(query) ||
                app.bundleId.localizedCaseInsensitiveContains(query) ||
                String(app.id).contains(query) ||
                (app.sellerName?.localizedCaseInsensitiveContains(query) ?? false)
        }

        switch sortOrder {
        case .newest:
            return filtered
        case .oldest:
            return Array(filtered.reversed())
        case .name:
            return filtered.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .size:
            return filtered.sorted { ($0.fileSizeBytes ?? 0) > ($1.fileSizeBytes ?? 0) }
        }
    }

    private var selectedApps: [AppItem] {
        filteredApps.filter { selectedAppIDs.contains($0.id) }
    }

    private var allFilteredSelected: Bool {
        !filteredApps.isEmpty && filteredApps.allSatisfy { selectedAppIDs.contains($0.id) }
    }

    var body: some View {
        NavigationView {
            ZStack(alignment: .bottom) {
                AppTheme.groupedBackground
                    .ignoresSafeArea()

                if let account = activeAccount {
                    ScrollView {
                        VStack(spacing: 12) {
                            headerControls

                            if service.isLoadingOwnedApps && allApps.isEmpty {
                                VStack(spacing: 14) {
                                    ProgressView()
                                        .scaleEffect(1.15)
                                    Text("Đang đồng bộ danh sách đã mua từ Apple...")
                                        .font(.subheadline)
                                        .foregroundColor(.secondary)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.top, 72)
                            } else if let err = service.ownedAppsError, allApps.isEmpty {
                                ModernEmptyState(
                                    icon: "exclamationmark.triangle.fill",
                                    title: "Không thể tải danh sách đã mua",
                                    subtitle: err,
                                    gradient: AppTheme.coralGradient,
                                    tintColor: .red,
                                    actionTitle: "Thử lại",
                                    actionIcon: "arrow.clockwise",
                                    action: {
                                        Task { await service.loadOwnedApps(for: account, refresh: true) }
                                    }
                                )
                                .padding(.top, 12)
                            } else if allApps.isEmpty {
                                ModernEmptyState(
                                    icon: "bag",
                                    title: "Chưa có ứng dụng đã mua",
                                    subtitle: "Tài khoản \(account.email) chưa có lịch sử ứng dụng hoặc đang đồng bộ.",
                                    gradient: AppTheme.primaryGradient,
                                    actionTitle: "Đồng bộ lại",
                                    actionIcon: "arrow.clockwise",
                                    action: {
                                        Task { await service.loadOwnedApps(for: account, refresh: true) }
                                    }
                                )
                                .padding(.top, 12)
                            } else if filteredApps.isEmpty {
                                ModernEmptyState(
                                    icon: "magnifyingglass",
                                    title: "Không tìm thấy ứng dụng",
                                    subtitle: "Không có ứng dụng đã mua nào khớp với bộ lọc hoặc từ khóa hiện tại.",
                                    gradient: AppTheme.slateGradient,
                                    compact: true
                                )
                                .padding(.top, 12)
                            } else {
                                appsListContent(account: account)
                            }
                        }
                        .padding(.top, 4)
                        .padding(.bottom, isSelectionMode ? 92 : 24)
                    }
                    .refreshable {
                        await service.loadOwnedApps(for: account, refresh: true)
                    }

                    if isSelectionMode {
                        batchDownloadBar
                            .zIndex(5)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                } else {
                    ScrollView {
                        ModernEmptyState(
                            icon: "person.crop.circle.badge.exclamationmark",
                            title: "Chưa đăng nhập Apple ID",
                            subtitle: "Đăng nhập tài khoản Apple ID để xem toàn bộ ứng dụng đã mua, bao gồm cả ứng dụng đã bị gỡ khỏi App Store.",
                            gradient: AppTheme.amberGradient,
                            tintColor: .orange,
                            actionTitle: "Đi tới Tài khoản",
                            actionIcon: "person.badge.plus",
                            action: onOpenAccounts
                        )
                        .padding(.top, 20)
                    }
                }
            }
            .animation(.spring(response: 0.32, dampingFraction: 0.85), value: isSelectionMode)
            .navigationTitle("Đã mua")
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Tìm trong danh sách đã mua..."
            )
            .autocapitalization(.none)
            .disableAutocorrection(true)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarLeading) {
                    if isSelectionMode && !filteredApps.isEmpty {
                        Button(allFilteredSelected ? "Bỏ chọn" : "Chọn tất cả") {
                            if allFilteredSelected {
                                selectedAppIDs.removeAll()
                            } else {
                                selectedAppIDs = Set(filteredApps.map(\.id))
                            }
                        }
                    }
                }

                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if let account = activeAccount {
                        if !isSelectionMode && service.accounts.count > 1 {
                            Menu {
                                ForEach(service.accounts) { acc in
                                    Button {
                                        service.selectedAccountId = acc.id
                                    } label: {
                                        HStack {
                                            Text("\(acc.email) (\(acc.storefrontCountryCode))")
                                            if acc.id == account.id {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            } label: {
                                Image(systemName: "person.crop.circle")
                            }
                        }

                        if !allApps.isEmpty {
                            Button(isSelectionMode ? "Xong" : "Chọn") {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    isSelectionMode.toggle()
                                    if !isSelectionMode {
                                        selectedAppIDs.removeAll()
                                    }
                                }
                            }
                        }

                        if !isSelectionMode {
                            Button {
                                Task { await service.loadOwnedApps(for: account, refresh: true) }
                            } label: {
                                if service.isLoadingOwnedApps {
                                    ProgressView()
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                            }
                            .disabled(service.isLoadingOwnedApps)
                        }
                    }
                }
            }
            .task(id: activeAccount?.id) {
                isSelectionMode = false
                selectedAppIDs.removeAll()
                guard let account = activeAccount else { return }
                await service.loadOwnedApps(for: account, refresh: false)
            }
            .onChange(of: isSelectionMode) { active in
                service.isBottomSelectionBarVisible = active
                if active {
                    service.dismissToast()
                }
            }
            .onAppear {
                service.isBottomSelectionBarVisible = isSelectionMode
            }
            .onDisappear {
                if isSelectionMode {
                    service.isBottomSelectionBarVisible = false
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private var headerControls: some View {
        VStack(spacing: 10) {
            LiquidGlassGroup(spacing: 6) {
                HStack(spacing: 6) {
                    filterChip(title: "Tất cả (\(allApps.count))", option: .all)
                    filterChip(title: "iPhone", option: .iphone)
                    filterChip(title: "iPad", option: .ipad)
                    if delistedCount > 0 || selectedFilter == .delisted {
                        filterChip(title: "Đã gỡ (\(delistedCount))", option: .delisted)
                    }
                }
                .padding(.vertical, 4)
            }

            if let account = activeAccount, !allApps.isEmpty {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(account.email)
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        if let cachedData {
                            Text("\(filteredApps.count)/\(cachedData.totalCount) ứng dụng")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                    }

                    Spacer(minLength: 8)

                    LiquidGlassGroup(spacing: 6) {
                        Menu {
                            ForEach(SortOption.allCases) { option in
                                Button {
                                    sortOrder = option
                                } label: {
                                    HStack {
                                        Text(option.rawValue)
                                        if sortOrder == option {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.up.arrow.down")
                                    .font(.caption.weight(.semibold))
                                Text(sortOrder.rawValue)
                                    .font(.caption)
                                    .fontWeight(.semibold)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .foregroundColor(.primary)
                            .liquidGlassCapsule(interactive: true)
                        }
                    }
                }
                .padding(.horizontal, 2)
            }
        }
        .padding(.horizontal, 16)
    }

    private func filterChip(title: String, option: FilterOption) -> some View {
        let isSelected = (selectedFilter == option)
        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                selectedFilter = option
            }
        } label: {
            Text(title)
                .font(.caption)
                .fontWeight(.semibold)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 8)
                .padding(.vertical, 8)
                .foregroundColor(isSelected ? .white : .primary)
                .liquidGlassCapsule(tint: isSelected ? Color.accentColor.opacity(0.75) : nil, interactive: true)
        }
        .buttonStyle(.plain)
    }

    private func appsListContent(account: AppleAccount) -> some View {
        LazyVStack(spacing: 10) {
            if let err = service.ownedAppsError {
                ModernCard(padding: 12, cornerRadius: 14) {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text(err)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                }
            }

            ForEach(filteredApps) { app in
                let platform = preferredPlatform(for: app)
                if isSelectionMode {
                    Button {
                        toggleSelection(for: app.id)
                    } label: {
                        PurchasedAppRow(
                            app: app,
                            isSelectionMode: true,
                            isSelected: selectedAppIDs.contains(app.id),
                            onDownload: {}
                        )
                    }
                    .buttonStyle(.plain)
                } else {
                    NavigationLink {
                        AppDetailView(app: app, platform: platform, onOpenDownloads: onOpenDownloads)
                    } label: {
                        PurchasedAppRow(
                            app: app,
                            isSelectionMode: false,
                            isSelected: false,
                            onDownload: {
                                startDownload(app)
                            }
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            if let cached = cachedData, cached.hasMore {
                Button {
                    Task { await service.loadMoreOwnedApps(for: account) }
                } label: {
                    if service.isLoadingMoreOwnedApps {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Đang tải thêm...")
                        }
                    } else {
                        Text("Tải thêm ứng dụng đã mua (\(allApps.count)/\(cached.totalCount))")
                    }
                }
                .buttonStyle(ModernSecondaryButtonStyle())
                .disabled(service.isLoadingMoreOwnedApps)
                .padding(.top, 6)
            }
        }
        .padding(.horizontal, 16)
    }

    private var batchDownloadBar: some View {
        let count = selectedApps.count
        let barContent = HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Đã chọn \(count) ứng dụng")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                if let account = activeAccount {
                    Text(account.email)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Button {
                let targets = selectedApps
                for app in targets {
                    let label = app.version.isEmpty ? "Latest" : app.version
                    service.startDownload(
                        app: app,
                        versionLabel: label,
                        platform: preferredPlatform(for: app)
                    )
                }
                selectedAppIDs.removeAll()
                isSelectionMode = false
                let accountEmail = activeAccount?.email ?? ""
                service.showToast(
                    kind: .download(accountEmail: accountEmail),
                    icon: "arrow.down.circle.fill",
                    title: "Đã thêm \(targets.count) ứng dụng vào hàng đợi tải",
                    subtitle: accountEmail.isEmpty ? nil : "Lưu vào thư mục \(accountEmail)",
                    actionTitle: "Xem"
                )
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down.circle.fill")
                    Text("Tải \(count) ứng dụng")
                }
                .font(.caption.weight(.bold))
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(count == 0 ? Color.secondary.opacity(0.25) : Color.accentColor)
                .foregroundColor(.white)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(count == 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)

        return Group {
            if #available(iOS 26.0, *) {
                barContent
                    .liquidGlassRoundedRect(cornerRadius: 20, interactive: false)
            } else {
                barContent
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 0.75)
                    )
            }
        }
        .shadow(color: Color.black.opacity(0.14), radius: 14, x: 0, y: 6)
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    private func toggleSelection(for id: Int64) {
        if selectedAppIDs.contains(id) {
            selectedAppIDs.remove(id)
        } else {
            selectedAppIDs.insert(id)
        }
    }

    private func preferredPlatform(for app: AppItem) -> String {
        if selectedFilter == .ipad && (app.platforms?.contains("ipad") == true) {
            return "ipad"
        }
        if let platforms = app.platforms, !platforms.isEmpty, !platforms.contains("iphone"), platforms.contains("ipad") {
            return "ipad"
        }
        return "iphone"
    }

    private func startDownload(_ app: AppItem) {
        let label = app.version.isEmpty ? "Latest" : app.version
        service.startDownload(app: app, versionLabel: label, platform: preferredPlatform(for: app))
        let accountEmail = activeAccount?.email ?? ""
        service.showToast(
            kind: .download(accountEmail: accountEmail),
            icon: "arrow.down.circle.fill",
            title: "Đang tải \(app.name)",
            subtitle: accountEmail.isEmpty ? nil : "Lưu vào thư mục \(accountEmail)",
            actionTitle: "Xem"
        )
    }
}

private struct PurchasedAppRow: View {
    let app: AppItem
    let isSelectionMode: Bool
    let isSelected: Bool
    let onDownload: () -> Void

    var body: some View {
        ModernCard(padding: 13, cornerRadius: 16) {
            HStack(spacing: 12) {
                if isSelectionMode {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundColor(isSelected ? .accentColor : .secondary.opacity(0.6))
                }

                AppIconView(urlString: app.artworkUrl, size: 56)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(app.name.isEmpty ? "App #\(app.id)" : app.name)
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundColor(.primary)
                            .lineLimit(1)

                        if app.isRemovedFromStore {
                            Text("Đã gỡ")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.16))
                                .foregroundColor(.orange)
                                .clipShape(Capsule())
                        }
                    }

                    if let seller = app.sellerName, !seller.isEmpty {
                        Text(seller)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    } else {
                        Text(app.bundleId.isEmpty ? "ID: \(app.id)" : app.bundleId)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    HStack(spacing: 6) {
                        if !app.version.isEmpty {
                            Text("v\(app.version)")
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(AppTheme.subtleSurface)
                                .foregroundColor(.secondary)
                                .clipShape(Capsule())
                        }
                        if let sizeText = app.formattedFileSize {
                            Text(sizeText)
                                .font(.caption2.weight(.medium))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        if let dateText = app.formattedPurchaseDate {
                            Text(app.formattedFileSize != nil ? "• \(dateText)" : dateText)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                    }
                }

                Spacer(minLength: 6)

                if !isSelectionMode {
                    Button(action: onDownload) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down")
                                .font(.caption.weight(.bold))
                            Text("Tải")
                                .font(.caption.weight(.semibold))
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.accentColor.opacity(0.14))
                        .foregroundColor(.accentColor)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

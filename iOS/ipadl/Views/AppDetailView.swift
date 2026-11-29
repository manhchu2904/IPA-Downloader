import SwiftUI
import UIKit

struct AppDetailView: View {
    @EnvironmentObject private var service: IPAToolService

    let app: AppItem
    let platform: String
    var onOpenDownloads: () -> Void = {}

    @State private var versionHistory: VersionHistory?
    @State private var resolvedMetadata: [String: VersionMetadata] = [:]
    @State private var isLoadingVersions = false
    @State private var loadingVersionId: String?
    @State private var versionFilterText: String = ""
    @State private var showManualVersionAlert = false
    @State private var manualVersionIdInput: String = ""
    @State private var errorMessage: String?

    private var activeAccountEmail: String {
        service.selectedAccount?.email ?? "Chưa chọn tài khoản"
    }

    private func filteredVersionIDs(from orderedIds: [String]) -> [String] {
        let query = versionFilterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return orderedIds }
        return orderedIds.filter { vid in
            if vid.localizedCaseInsensitiveContains(query) {
                return true
            }
            if let displayVer = resolvedMetadata[vid]?.displayVersion,
               displayVer.localizedCaseInsensitiveContains(query) {
                return true
            }
            if let dateStr = resolvedMetadata[vid]?.releaseDate,
               dateStr.localizedCaseInsensitiveContains(query) {
                return true
            }
            return false
        }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            AppTheme.groupedBackground
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 16) {
                    heroCard
                    metadataCard
                    versionHistorySection
                }
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .padding(.bottom, 84)
            }
        }
        .navigationTitle(app.name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if versionHistory == nil && !isLoadingVersions {
                loadVersions()
            }
        }
        .alert("Nhập External Version ID", isPresented: $showManualVersionAlert) {
            TextField("Ví dụ: 871234567", text: $manualVersionIdInput)
                .keyboardType(.numberPad)
            Button("Tải ngay") {
                let cleaned = manualVersionIdInput.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { return }
                let label = resolvedMetadata[cleaned]?.displayVersion ?? cleaned
                triggerDownload(externalVersionId: cleaned, versionLabel: label)
            }
            Button("Hủy", role: .cancel) {}
        } message: {
            Text("Nhập mã số External Version ID của phiên bản bạn muốn tải cho \(app.name).")
        }
    }

    private var heroCard: some View {
        ModernCard(padding: 18, cornerRadius: 20) {
            VStack(spacing: 16) {
                HStack(alignment: .top, spacing: 15) {
                    AppIconView(urlString: app.artworkUrl, size: 80)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(app.name)
                            .font(.headline)
                            .fixedSize(horizontal: false, vertical: true)

                        if let seller = app.sellerName, !seller.isEmpty {
                            Text(seller)
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                if !app.version.isEmpty {
                                    ModernStatusPill(text: "v\(app.version)", color: .accentColor, icon: "tag.fill")
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                ModernStatusPill(
                                    text: app.price <= 0 ? "Miễn phí" : app.formattedPrice,
                                    color: app.price <= 0 ? .green : .orange,
                                    icon: app.price <= 0 ? "checkmark" : "cart.fill"
                                )
                                .fixedSize(horizontal: true, vertical: false)
                            }

                            let platformTitle = platform == "ipad" ? "iPad" : "iPhone"
                            let platformAndOSText = app.minimumOSLabel.map { "\(platformTitle) • \($0)" } ?? platformTitle

                            HStack(spacing: 6) {
                                ModernStatusPill(
                                    text: platformAndOSText,
                                    color: .secondary,
                                    icon: platform == "ipad" ? "ipad" : "iphone"
                                )
                                .fixedSize(horizontal: true, vertical: false)

                                if let sizeText = app.formattedFileSize {
                                    ModernStatusPill(text: sizeText, color: .secondary, icon: "internaldrive.fill")
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }

                            if app.isRemovedFromStore {
                                ModernStatusPill(text: "Đã gỡ khỏi Store", color: .orange, icon: "archivebox.fill")
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                        .padding(.top, 2)
                    }

                    Spacer(minLength: 0)
                }

                if app.isRemovedFromStore {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .font(.caption)
                            .foregroundColor(.orange)
                        Text("Ứng dụng đã bị gỡ khỏi App Store công khai nhưng vẫn có thể tải lại nếu tài khoản của bạn từng sở hữu.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Color.orange.opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                LiquidGlassGroup(spacing: 10) {
                    VStack(spacing: 10) {
                        Button {
                            let label = app.version.isEmpty ? "Latest" : app.version
                            let latestVid = versionHistory?.latestVersionId ?? ""
                            triggerDownload(externalVersionId: latestVid, versionLabel: label)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.down.circle.fill")
                                Text(app.version.isEmpty
                                     ? "Tải phiên bản mới nhất"
                                     : "Tải phiên bản mới nhất (v\(app.version))")
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                        }
                        .buttonStyle(ModernPrimaryButtonStyle())

                        Button {
                            manualVersionIdInput = ""
                            showManualVersionAlert = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "number.circle.fill")
                                Text("Nhập Version ID thủ công")
                            }
                        }
                        .buttonStyle(ModernSecondaryButtonStyle())
                    }
                }
            }
        }
    }

    private var metadataCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            ModernSectionHeader(title: "Thông tin gói ứng dụng")

            ModernCard(padding: 0, cornerRadius: 16) {
                VStack(spacing: 0) {
                    copyableInfoRow(icon: "shippingbox.fill", gradient: AppTheme.primaryGradient, title: "Bundle ID", value: app.bundleId)
                    Divider().padding(.leading, 54)
                    copyableInfoRow(icon: "number", gradient: AppTheme.purpleGradient, title: "App ID", value: String(app.id))
                    if let sizeText = app.formattedFileSize {
                        Divider().padding(.leading, 54)
                        staticInfoRow(icon: "internaldrive.fill", gradient: AppTheme.slateGradient, title: "Dung lượng", value: sizeText)
                    }
                    if let minOS = app.minimumOsVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !minOS.isEmpty {
                        Divider().padding(.leading, 54)
                        staticInfoRow(icon: "iphone", gradient: AppTheme.amberGradient, title: "Yêu cầu iOS", value: "iOS \(minOS) trở lên")
                    }
                    Divider().padding(.leading, 54)

                    HStack(spacing: 12) {
                        ModernIconBadge(systemName: "person.crop.circle.fill", gradient: AppTheme.emeraldGradient, size: 30, cornerRadius: 8)
                        Text("Apple ID tải về")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Spacer(minLength: 10)

                        if service.accounts.count > 1 {
                            Menu {
                                ForEach(service.accounts) { account in
                                    Button {
                                        service.selectedAccountId = account.id
                                    } label: {
                                        HStack {
                                            Text("\(account.email) (\(account.storefrontCountryCode))")
                                            if account.id == service.selectedAccount?.id {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(activeAccountEmail)
                                        .font(.subheadline)
                                        .fontWeight(.medium)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.caption)
                                }
                            }
                        } else {
                            Text(activeAccountEmail)
                                .font(.subheadline)
                                .foregroundColor(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                }
            }

            Text("File .ipa tải xong sẽ được lưu riêng vào thư mục của Apple ID: \(activeAccountEmail)")
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.horizontal, 6)
        }
    }

    private func staticInfoRow(icon: String, gradient: LinearGradient, title: String, value: String) -> some View {
        HStack(spacing: 12) {
            ModernIconBadge(systemName: icon, gradient: gradient, size: 30, cornerRadius: 8)
            Text(title)
                .font(.subheadline)
                .foregroundColor(.secondary)
            Spacer(minLength: 10)
            Text(value)
                .font(.subheadline)
                .foregroundColor(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private func copyableInfoRow(icon: String, gradient: LinearGradient, title: String, value: String) -> some View {
        Button {
            UIPasteboard.general.string = value
            service.showToast(
                kind: .info,
                icon: "checkmark.circle.fill",
                title: "Đã sao chép \(title)"
            )
        } label: {
            HStack(spacing: 12) {
                ModernIconBadge(systemName: icon, gradient: gradient, size: 30, cornerRadius: 8)
                Text(title)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer(minLength: 10)
                Text(value)
                    .font(.subheadline)
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Image(systemName: "doc.on.doc")
                    .font(.caption)
                    .foregroundColor(.secondary.opacity(0.7))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var versionHistorySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            ModernSectionHeader(
                title: "Lịch sử phiên bản",
                trailing: versionHistory.map { "\($0.versionIds.count) bản" }
            )

            if isLoadingVersions {
                ModernCard(padding: 20, cornerRadius: 16) {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Đang tải danh sách lịch sử phiên bản...")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                }
            } else if let history = versionHistory {
                let orderedIds = Array(history.versionIds.reversed())
                if orderedIds.isEmpty {
                    ModernCard(padding: 16, cornerRadius: 16) {
                        Text("Không có dữ liệu phiên bản cũ.")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    if orderedIds.count > 5 {
                        HStack(spacing: 10) {
                            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                                .foregroundColor(.secondary)
                            TextField("Lọc phiên bản (vd: 8.5, 2025, hoặc ID)...", text: $versionFilterText)
                                .font(.subheadline)
                                .autocapitalization(.none)
                                .disableAutocorrection(true)
                            if !versionFilterText.isEmpty {
                                Button {
                                    versionFilterText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .liquidGlassRoundedRect(cornerRadius: 13, interactive: false)
                    }

                    let visibleIds = filteredVersionIDs(from: orderedIds)
                    if visibleIds.isEmpty {
                        ModernCard(padding: 16, cornerRadius: 16) {
                            Text("Không có phiên bản nào khớp với \"\(versionFilterText)\".")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    } else {
                        ModernCard(padding: 0, cornerRadius: 16) {
                            LazyVStack(spacing: 0) {
                                ForEach(visibleIds, id: \.self) { vid in
                                    versionRow(
                                        vid: vid,
                                        latestId: history.latestVersionId,
                                        showDivider: vid != visibleIds.last
                                    )
                                }
                            }
                        }
                    }
                }
            } else {
                Button {
                    loadVersions()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath")
                        Text("Tải lịch sử phiên bản")
                    }
                }
                .buttonStyle(ModernSecondaryButtonStyle())
            }

            if let errorMessage {
                ModernCard(padding: 12, cornerRadius: 14) {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                        Text(errorMessage)
                            .foregroundColor(.red)
                            .font(.footnote)
                        Spacer()
                    }
                }
            }

            Text("Số phiên bản (vd: v1.2.3) được ánh xạ từ danh mục công khai. Nhấn giữ vào một phiên bản để sao chép nhanh ID hoặc số phiên bản.")
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.horizontal, 6)
        }
    }

    @ViewBuilder
    private func versionRow(vid: String, latestId: String, showDivider: Bool) -> some View {
        let meta = resolvedMetadata[vid]
        let isLatest = (vid == latestId)
        let displayVer = meta?.displayVersion ?? (isLatest ? app.version : nil)

        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if let displayVer, !displayVer.isEmpty {
                        Text("v\(displayVer)")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else if loadingVersionId == vid {
                        Text("Đang lấy phiên bản...")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    } else {
                        Text("Version ID: \(vid)")
                            .font(.subheadline)
                            .fontWeight(.medium)
                            .lineLimit(1)
                    }

                    if isLatest {
                        ModernStatusPill(text: "Mới nhất", color: .accentColor, icon: "sparkles")
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                HStack(spacing: 6) {
                    Text("ID: \(vid)")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundColor(.secondary)
                    if let dateStr = formattedDate(meta?.releaseDate) {
                        Text("• \(dateStr)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                if displayVer == nil {
                    Button {
                        fetchMetadata(versionId: vid)
                    } label: {
                        if loadingVersionId == vid {
                            ProgressView()
                                .scaleEffect(0.85)
                                .frame(width: 32, height: 32)
                        } else {
                            Image(systemName: "info.circle")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .frame(width: 32, height: 32)
                                .background(AppTheme.subtleSurface)
                                .clipShape(Circle())
                        }
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    let label = displayVer ?? vid
                    triggerDownload(externalVersionId: vid, versionLabel: label)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down")
                            .font(.caption.weight(.bold))
                        Text("Tải")
                            .font(.caption)
                            .fontWeight(.semibold)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color.accentColor.opacity(0.14))
                    .foregroundColor(.accentColor)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .overlay(alignment: .bottom) {
            if showDivider {
                Divider().padding(.leading, 14)
            }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button {
                let label = displayVer ?? vid
                triggerDownload(externalVersionId: vid, versionLabel: label)
            } label: {
                Label("Tải phiên bản này", systemImage: "arrow.down.circle")
            }
            Button {
                UIPasteboard.general.string = vid
                service.showToast(
                    kind: .info,
                    icon: "checkmark.circle.fill",
                    title: "Đã sao chép Version ID"
                )
            } label: {
                Label("Sao chép Version ID (\(vid))", systemImage: "doc.on.doc")
            }
            if let displayVer, !displayVer.isEmpty {
                Button {
                    UIPasteboard.general.string = "v\(displayVer) (\(vid))"
                    service.showToast(
                        kind: .info,
                        icon: "checkmark.circle.fill",
                        title: "Đã sao chép v\(displayVer)"
                    )
                } label: {
                    Label("Sao chép v\(displayVer)", systemImage: "tag")
                }
            }
        }
    }

    private func triggerDownload(externalVersionId: String, versionLabel: String) {
        service.startDownload(app: app, externalVersionId: externalVersionId, versionLabel: versionLabel, platform: platform)
        service.showToast(
            kind: .download(accountEmail: activeAccountEmail),
            icon: "arrow.down.circle.fill",
            title: "Đang tải \(app.name) v\(versionLabel)",
            subtitle: "Lưu vào thư mục \(activeAccountEmail)",
            actionTitle: "Xem"
        )
    }

    private func formattedDate(_ isoString: String?) -> String? {
        guard let isoString, !isoString.isEmpty else { return nil }
        return String(isoString.prefix(10))
    }

    private func loadVersions() {
        isLoadingVersions = true
        errorMessage = nil
        Task {
            defer { isLoadingVersions = false }
            let publicDir = await service.fetchPublicVersionDirectory(appId: app.id, platform: platform)

            // Fast path (<0.3s): immediately display the public version directory if available
            // without waiting 5-8s for Unicorn StoreAMD + volumeStoreDownloadProduct.
            if !publicDir.ordered.isEmpty {
                let newestFirstIds = publicDir.ordered.map { $0.versionId }
                let fastHistory = VersionHistory(
                    latestVersionId: newestFirstIds.first ?? "",
                    versionIds: Array(newestFirstIds.reversed())
                )
                versionHistory = fastHistory
                hydrateCachedMetadata(for: fastHistory, publicMap: publicDir.map)
                return
            }

            // Fallback path for rare/new apps not yet indexed in the public version directory
            do {
                let history = try await service.listVersions(for: app, platform: platform, purchaseIfNeeded: false)
                versionHistory = history
                hydrateCachedMetadata(for: history, publicMap: publicDir.map)
            } catch {
                do {
                    let history = try await service.listVersions(for: app, platform: platform, purchaseIfNeeded: true)
                    versionHistory = history
                    hydrateCachedMetadata(for: history, publicMap: publicDir.map)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func hydrateCachedMetadata(for history: VersionHistory, publicMap: [String: VersionMetadata]) {
        if !history.latestVersionId.isEmpty && !app.version.isEmpty {
            resolvedMetadata[history.latestVersionId] = VersionMetadata(
                versionId: history.latestVersionId,
                displayVersion: app.version,
                releaseDate: publicMap[history.latestVersionId]?.releaseDate
            )
        }
        for vid in history.versionIds {
            if let pub = publicMap[vid] {
                resolvedMetadata[vid] = pub
            } else if let cached = service.cachedVersionMetadata(appId: app.id, versionId: vid, platform: platform) {
                resolvedMetadata[vid] = cached
            }
        }
    }

    private func fetchMetadata(versionId: String) {
        loadingVersionId = versionId
        Task {
            defer {
                if loadingVersionId == versionId {
                    loadingVersionId = nil
                }
            }
            do {
                let meta = try await service.versionMetadata(for: app, versionId: versionId, platform: platform)
                resolvedMetadata[versionId] = meta
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

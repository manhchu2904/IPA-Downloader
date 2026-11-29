import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct DownloadsView: View {
    @EnvironmentObject private var service: IPAToolService

    var onOpenSearch: () -> Void = {}

    @State private var shareItems: IdentifiableShareItems?
    @State private var showFileImporter: Bool = false
    @State private var selectedAccountFilter: String = "ALL"
    @State private var searchText: String = ""
    @State private var fileToRename: DownloadedIPA?
    @State private var newFileName: String = ""
    @State private var renameError: String?
    @State private var confirmDeleteAccount: String?
    @State private var fileToInstall: DownloadedIPA?
    @State private var isSelectionMode: Bool = false
    @State private var selectedFileIDs: Set<URL> = []
    @State private var confirmDeleteSelected: Bool = false

    private var availableAccountGroups: [String] {
        let emails = Set(service.downloadedFiles.map { $0.accountEmail })
        return emails.sorted { a, b in
            if a == IPAToolService.uncategorizedAccountLabel { return false }
            if b == IPAToolService.uncategorizedAccountLabel { return true }
            return a.lowercased() < b.lowercased()
        }
    }

    private var filteredFiles: [DownloadedIPA] {
        service.downloadedFiles.filter { file in
            let matchesAccount = (selectedAccountFilter == "ALL" || file.accountEmail == selectedAccountFilter)
            let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchesSearch = trimmedSearch.isEmpty ||
                file.name.localizedCaseInsensitiveContains(trimmedSearch) ||
                file.accountEmail.localizedCaseInsensitiveContains(trimmedSearch)
            return matchesAccount && matchesSearch
        }
    }

    private var groupedAccountKeys: [String] {
        if selectedAccountFilter != "ALL" {
            return availableAccountGroups.filter { $0 == selectedAccountFilter }
        }
        return availableAccountGroups.filter { group in
            filteredFiles.contains { $0.accountEmail == group }
        }
    }

    private var totalStorageBytes: Int64 {
        filteredFiles.reduce(0) { $0 + $1.size }
    }

    private var selectedFiles: [DownloadedIPA] {
        filteredFiles.filter { selectedFileIDs.contains($0.id) }
    }

    private var selectedStorageBytes: Int64 {
        selectedFiles.reduce(0) { $0 + $1.size }
    }

    private var allFilteredSelected: Bool {
        !filteredFiles.isEmpty && filteredFiles.allSatisfy { selectedFileIDs.contains($0.id) }
    }

    var body: some View {
        NavigationView {
            ZStack(alignment: .bottom) {
                AppTheme.groupedBackground
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        if !service.activeDownloads.isEmpty {
                            activeDownloadsSection
                        }

                        if !service.downloadedFiles.isEmpty {
                            storageSummaryCard
                        }

                        if service.downloadedFiles.isEmpty && service.activeDownloads.isEmpty {
                            VStack(spacing: 12) {
                                ModernEmptyState(
                                    icon: "arrow.down.doc.fill",
                                    title: "Chưa có file .ipa nào",
                                    subtitle: "Các gói .ipa tải từ App Store sẽ tự động phân loại theo từng tài khoản Apple ID để cài đặt trực tiếp hoặc chia sẻ.",
                                    gradient: AppTheme.primaryGradient,
                                    actionTitle: "Tìm ứng dụng ngay",
                                    actionIcon: "magnifyingglass",
                                    action: onOpenSearch
                                )

                                Button {
                                    showFileImporter = true
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "folder.badge.plus")
                                        Text("Duyệt & Nhập file .ipa từ máy")
                                    }
                                }
                                .buttonStyle(ModernSecondaryButtonStyle())

                                Button {
                                    service.openInFilesApp()
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "folder.fill")
                                        Text("Mở thư mục trong ứng dụng Tệp")
                                    }
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.secondary)
                                    .padding(.top, 2)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.top, 16)
                        } else if !service.downloadedFiles.isEmpty && groupedAccountKeys.isEmpty {
                            ModernEmptyState(
                                icon: "doc.text.magnifyingglass",
                                title: "Không tìm thấy gói .ipa",
                                subtitle: "Không có file nào khớp với từ khóa hoặc bộ lọc hiện tại.",
                                gradient: AppTheme.slateGradient,
                                compact: true
                            )
                            .padding(.top, 12)
                        } else {
                            ForEach(groupedAccountKeys, id: \.self) { accountEmail in
                                accountFilesSection(accountEmail: accountEmail)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, isSelectionMode ? 96 : 28)
                }

                if isSelectionMode {
                    selectionActionBar
                        .zIndex(5)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.32, dampingFraction: 0.85), value: isSelectionMode)
            .navigationTitle("Tải xuống")
            .onChange(of: isSelectionMode) { active in
                service.isBottomSelectionBarVisible = active
                if active {
                    service.dismissToast()
                }
            }
            .onAppear {
                service.isBottomSelectionBarVisible = isSelectionMode
                if let pending = service.pendingFileToInstall {
                    fileToInstall = pending
                    service.pendingFileToInstall = nil
                }
            }
            .onChange(of: service.pendingFileToInstall) { pending in
                guard let pending else { return }
                fileToInstall = pending
                service.pendingFileToInstall = nil
            }
            .onDisappear {
                if isSelectionMode {
                    service.isBottomSelectionBarVisible = false
                }
            }
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Tìm kiếm file .ipa hoặc Apple ID..."
            )
            .autocapitalization(.none)
            .disableAutocorrection(true)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarLeading) {
                    if isSelectionMode && !filteredFiles.isEmpty {
                        Button(allFilteredSelected ? "Bỏ chọn" : "Chọn tất cả") {
                            if allFilteredSelected {
                                selectedFileIDs.removeAll()
                            } else {
                                selectedFileIDs = Set(filteredFiles.map(\.id))
                            }
                        }
                    }
                }

                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if !service.downloadedFiles.isEmpty {
                        Button(isSelectionMode ? "Xong" : "Chọn") {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isSelectionMode.toggle()
                                if !isSelectionMode {
                                    selectedFileIDs.removeAll()
                                }
                            }
                        }
                    }

                    if !isSelectionMode {
                        if !service.downloadedFiles.isEmpty {
                            Menu {
                                if selectedAccountFilter != "ALL" {
                                    Button(role: .destructive) {
                                        confirmDeleteAccount = selectedAccountFilter
                                    } label: {
                                        Label("Xóa tất cả IPA của \(selectedAccountFilter)", systemImage: "trash")
                                    }
                                }
                                ForEach(availableAccountGroups, id: \.self) { email in
                                    Button(role: .destructive) {
                                        confirmDeleteAccount = email
                                    } label: {
                                        Label("Xóa nhóm: \(email)", systemImage: "folder.badge.minus")
                                    }
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                        }

                        Button {
                            showFileImporter = true
                        } label: {
                            Image(systemName: "folder.badge.plus")
                        }

                        Button {
                            service.refreshDownloadedFiles()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                }
            }
            .sheet(isPresented: $showFileImporter) {
                IPADocumentPicker { urls in
                    service.importIPAFiles(from: urls, autoInstallSingle: true)
                }
            }
            .sheet(item: $shareItems) { item in
                ShareSheet(activityItems: item.urls)
            }
            .sheet(item: $fileToInstall) { file in
                IPAInstallerSheet(file: file)
                    .environmentObject(service)
            }
            .alert("Đổi tên file .ipa", isPresented: Binding(
                get: { fileToRename != nil },
                set: { if !$0 { fileToRename = nil } }
            )) {
                TextField("Tên file .ipa", text: $newFileName)
                Button("Lưu") {
                    if let file = fileToRename {
                        do {
                            try service.renameDownloadedFile(file, newName: newFileName)
                        } catch {
                            renameError = error.localizedDescription
                        }
                    }
                    fileToRename = nil
                }
                Button("Hủy", role: .cancel) {
                    fileToRename = nil
                }
            } message: {
                Text("Nhập tên mới cho file (vẫn giữ trong thư mục Apple ID hiện tại).")
            }
            .alert("Xác nhận xóa", isPresented: Binding(
                get: { confirmDeleteAccount != nil },
                set: { if !$0 { confirmDeleteAccount = nil } }
            )) {
                Button("Xóa tất cả", role: .destructive) {
                    if let acc = confirmDeleteAccount {
                        service.deleteDownloadedFiles(forAccount: acc)
                        if selectedAccountFilter == acc {
                            selectedAccountFilter = "ALL"
                        }
                    }
                    confirmDeleteAccount = nil
                }
                Button("Hủy", role: .cancel) {
                    confirmDeleteAccount = nil
                }
            } message: {
                Text("Bạn có chắc muốn xóa toàn bộ file .ipa đã tải bằng tài khoản \(confirmDeleteAccount ?? "")?")
            }
            .alert("Xóa \(selectedFiles.count) file đã chọn?", isPresented: $confirmDeleteSelected) {
                Button("Xóa", role: .destructive) {
                    let targets = selectedFiles
                    service.deleteDownloadedFilesWithUndo(targets)
                    selectedFileIDs.removeAll()
                    isSelectionMode = false
                }
                Button("Hủy", role: .cancel) {}
            } message: {
                Text("Các file đã xóa có thể hoàn tác trong 5 giây.")
            }
            .alert("Lỗi", isPresented: Binding(
                get: { renameError != nil },
                set: { if !$0 { renameError = nil } }
            )) {
                Button("Đóng", role: .cancel) {}
            } message: {
                Text(renameError ?? "")
            }
        }
        .navigationViewStyle(.stack)
    }

    private var storageSummaryCard: some View {
        ModernCard(padding: 15, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    ModernIconBadge(systemName: "archivebox.fill", gradient: AppTheme.primaryGradient, size: 38, cornerRadius: 11)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Kho gói .ipa đã lưu")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                        Text("\(filteredFiles.count) gói • \(availableAccountGroups.count) tài khoản")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: totalStorageBytes, countStyle: .file))
                        .font(.subheadline)
                        .fontWeight(.bold)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color.accentColor.opacity(0.12))
                        .foregroundColor(.accentColor)
                        .clipShape(Capsule())
                }

                if availableAccountGroups.count > 1 || selectedAccountFilter != "ALL" {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LiquidGlassGroup(spacing: 8) {
                            HStack(spacing: 8) {
                                filterChip(
                                    title: "Tất cả (\(service.downloadedFiles.count))",
                                    isSelected: selectedAccountFilter == "ALL"
                                ) {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        selectedAccountFilter = "ALL"
                                    }
                                }

                                ForEach(availableAccountGroups, id: \.self) { email in
                                    let count = service.downloadedFiles.filter { $0.accountEmail == email }.count
                                    filterChip(
                                        title: "\(email) (\(count))",
                                        isSelected: selectedAccountFilter == email
                                    ) {
                                        withAnimation(.easeInOut(duration: 0.18)) {
                                            selectedAccountFilter = email
                                        }
                                    }
                                }
                            }
                            .padding(.vertical, 6)
                            .padding(.horizontal, 2)
                        }
                    }
                    .liquidGlassScrollUnclipped()
                }

                HStack(spacing: 8) {
                    Button {
                        showFileImporter = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "folder.badge.plus")
                                .font(.caption.weight(.semibold))
                            Text("Nhập file .ipa từ máy")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.accentColor.opacity(0.12))
                        .foregroundColor(.accentColor)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        service.openInFilesApp()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "folder.fill")
                                .font(.caption.weight(.semibold))
                            Text("Mở thư mục trong Tệp")
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(AppTheme.subtleSurface)
                        .foregroundColor(.primary)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func filterChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption)
                .fontWeight(.semibold)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .foregroundColor(isSelected ? .white : .primary)
                .liquidGlassCapsule(tint: isSelected ? Color.accentColor.opacity(0.75) : nil, interactive: true)
        }
        .buttonStyle(.plain)
    }

    private var activeDownloadsSection: some View {
        let runningCount = service.activeDownloads.filter { $0.isRunning }.count
        let pausedCount = service.activeDownloads.filter { $0.isPaused }.count

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ModernSectionHeader(title: "Tiến trình tải (\(service.activeDownloads.count))")
                if runningCount >= 2 {
                    Button("Tạm dừng tất cả") {
                        service.pauseAllDownloads()
                    }
                    .font(.caption.weight(.semibold))
                } else if pausedCount >= 2 && runningCount == 0 {
                    Button("Tiếp tục tất cả") {
                        service.resumeAllDownloads()
                    }
                    .font(.caption.weight(.semibold))
                }
                if service.activeDownloads.contains(where: { $0.isCompleted || $0.isFailed }) {
                    Button("Xóa mục xong") {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            service.clearCompletedDownloads()
                        }
                    }
                    .font(.caption.weight(.semibold))
                }
            }

            ForEach(service.activeDownloads) { item in
                activeDownloadCard(item)
            }
        }
    }

    @ViewBuilder
    private func activeDownloadCard(_ item: ActiveDownload) -> some View {
        ModernCard(padding: 14, cornerRadius: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ModernIconBadge(
                        systemName: item.isFailed
                            ? "exclamationmark.triangle.fill"
                            : (item.isCompleted
                                ? "checkmark.circle.fill"
                                : (item.isPaused ? "pause.circle.fill" : "arrow.down.circle.fill")),
                        gradient: item.isFailed
                            ? AppTheme.coralGradient
                            : (item.isCompleted
                                ? AppTheme.emeraldGradient
                                : (item.isPaused ? AppTheme.amberGradient : AppTheme.primaryGradient)),
                        size: 34,
                        cornerRadius: 10
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(item.appName)
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .lineLimit(1)
                            Text("v\(item.versionLabel)")
                                .font(.caption2)
                                .fontWeight(.semibold)
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        Text(item.accountEmail)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 6)

                    if item.isRunning {
                        HStack(spacing: 6) {
                            if item.state != .patching {
                                Button {
                                    service.pauseDownload(id: item.id)
                                } label: {
                                    Image(systemName: "pause.fill")
                                        .font(.caption.weight(.bold))
                                        .foregroundColor(.orange)
                                        .frame(width: 28, height: 28)
                                        .background(Color.orange.opacity(0.14))
                                        .clipShape(Circle())
                                }
                                .buttonStyle(.plain)
                            }

                            Button {
                                service.cancelDownload(id: item.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption.weight(.bold))
                                    .foregroundColor(.red)
                                    .frame(width: 28, height: 28)
                                    .background(Color.red.opacity(0.12))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                        }
                    } else if item.isPaused {
                        HStack(spacing: 6) {
                            Button {
                                service.resumeDownload(id: item.id)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "play.fill")
                                        .font(.caption2.weight(.bold))
                                    Text("Tiếp tục")
                                        .font(.caption.weight(.semibold))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.accentColor.opacity(0.14))
                                .foregroundColor(.accentColor)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                service.cancelDownload(id: item.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption.weight(.bold))
                                    .foregroundColor(.red)
                                    .frame(width: 28, height: 28)
                                    .background(Color.red.opacity(0.12))
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                        }
                    } else if item.isFailed {
                        HStack(spacing: 6) {
                            Button {
                                service.retryDownload(id: item.id)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "arrow.clockwise")
                                        .font(.caption2.weight(.bold))
                                    Text("Thử lại")
                                        .font(.caption.weight(.semibold))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color.accentColor.opacity(0.14))
                                .foregroundColor(.accentColor)
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    service.removeFinishedDownloadEntry(id: item.id)
                                }
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption.weight(.bold))
                                    .foregroundColor(.secondary)
                                    .frame(width: 26, height: 26)
                                    .background(AppTheme.subtleSurface)
                                    .clipShape(Circle())
                            }
                            .buttonStyle(.plain)
                        }
                    } else {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                service.removeFinishedDownloadEntry(id: item.id)
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.bold))
                                .foregroundColor(.secondary)
                                .frame(width: 26, height: 26)
                                .background(AppTheme.subtleSurface)
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                if let err = item.errorMessage {
                    Text(err)
                        .font(.caption)
                        .foregroundColor(.red)
                } else if item.isCompleted {
                    ModernStatusPill(
                        text: "Hoàn tất • Đã lưu vào \(item.accountEmail)",
                        color: .green,
                        icon: "checkmark"
                    )
                } else {
                    VStack(spacing: 6) {
                        ProgressView(value: min(max(item.percent, 0), 1))
                            .tint(item.isPaused ? .orange : .accentColor)

                        HStack {
                            Text(stageLabel(item.stage))
                                .font(.caption)
                                .foregroundColor(item.isPaused ? .orange : .secondary)
                            if item.speedBytesPerSec > 0 && item.state == .downloading {
                                Text("• \(ByteCountFormatter.string(fromByteCount: Int64(item.speedBytesPerSec), countStyle: .file))/s")
                                    .font(.caption)
                                    .fontWeight(.semibold)
                                    .foregroundColor(.accentColor)
                            }
                            Spacer()
                            if item.totalBytes > 0 {
                                Text("\(ByteCountFormatter.string(fromByteCount: item.downloadedBytes, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: item.totalBytes, countStyle: .file))")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            } else if item.downloadedBytes > 0 {
                                Text(ByteCountFormatter.string(fromByteCount: item.downloadedBytes, countStyle: .file))
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func accountFilesSection(accountEmail: String) -> some View {
        let groupFiles = filteredFiles.filter { $0.accountEmail == accountEmail }
        let groupBytes = groupFiles.reduce(Int64(0)) { $0 + $1.size }

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "person.crop.circle.fill")
                    .font(.caption)
                    .foregroundColor(.accentColor)
                Text(accountEmail)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer()
                Text("\(groupFiles.count) file • \(ByteCountFormatter.string(fromByteCount: groupBytes, countStyle: .file))")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, 4)

            ModernCard(padding: 0, cornerRadius: 16) {
                VStack(spacing: 0) {
                    ForEach(groupFiles) { file in
                        downloadedFileRow(file, showDivider: file.id != groupFiles.last?.id)
                    }
                }
            }

            Text("Files > On My iPhone > IPA Downloader > IPAs > \(accountEmail)")
                .font(.caption2)
                .foregroundColor(.secondary)
                .padding(.horizontal, 6)
        }
    }

    @ViewBuilder
    private func downloadedFileRow(_ file: DownloadedIPA, showDivider: Bool) -> some View {
        let isSelected = selectedFileIDs.contains(file.id)
        let minOSLabel = service.ipaMetaCache[file.url]?.minimumOSLabel

        HStack(spacing: 12) {
            if isSelectionMode {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundColor(isSelected ? .accentColor : .secondary.opacity(0.6))
            }

            ModernIconBadge(systemName: "shippingbox.fill", gradient: AppTheme.purpleGradient, size: 36, cornerRadius: 10)

            VStack(alignment: .leading, spacing: 3) {
                Text(file.name)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Text(file.formattedSize)
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundColor(.accentColor)
                    if let minOSLabel {
                        Text("• \(minOSLabel)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                    Text("• \(file.createdAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            if !isSelectionMode {
                HStack(spacing: 8) {
                    Button {
                        fileToInstall = file
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down.app.fill")
                                .font(.caption)
                            Text("Cài")
                                .font(.caption)
                                .fontWeight(.bold)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(AppTheme.primaryGradient)
                        .foregroundColor(.white)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Menu {
                        Button {
                            fileToInstall = file
                        } label: {
                            Label("Cài đặt trực tiếp vào máy (OTA)", systemImage: "arrow.down.app.fill")
                        }

                        Button {
                            shareItems = IdentifiableShareItems(urls: [file.url])
                        } label: {
                            Label("Chia sẻ / Mở qua ESign, TrollStore...", systemImage: "square.and.arrow.up")
                        }

                        Button {
                            newFileName = file.name.replacingOccurrences(of: ".ipa", with: "")
                            fileToRename = file
                        } label: {
                            Label("Đổi tên file .ipa", systemImage: "pencil")
                        }

                        Button {
                            UIPasteboard.general.string = "\(file.name) (Apple ID: \(file.accountEmail), Size: \(file.formattedSize))"
                        } label: {
                            Label("Sao chép thông tin & Apple ID", systemImage: "doc.on.doc")
                        }

                        Divider()

                        Button(role: .destructive) {
                            service.deleteDownloadedFile(file)
                        } label: {
                            Label("Xóa file", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.secondary)
                            .frame(width: 30, height: 30)
                            .background(AppTheme.subtleSurface)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .overlay(alignment: .bottom) {
            if showDivider {
                Divider().padding(.leading, isSelectionMode ? 88 : 56)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard isSelectionMode else { return }
            if isSelected {
                selectedFileIDs.remove(file.id)
            } else {
                selectedFileIDs.insert(file.id)
            }
        }
        .task(id: "\(file.url.path)_\(file.size)") {
            await service.loadIPAMetadataIfNeeded(for: file)
        }
        .contextMenu {
            Button {
                fileToInstall = file
            } label: {
                Label("Cài đặt trực tiếp vào máy (OTA)", systemImage: "arrow.down.app.fill")
            }
            Button {
                shareItems = IdentifiableShareItems(urls: [file.url])
            } label: {
                Label("Chia sẻ / Mở bằng...", systemImage: "square.and.arrow.up")
            }
            Button {
                newFileName = file.name.replacingOccurrences(of: ".ipa", with: "")
                fileToRename = file
            } label: {
                Label("Đổi tên file", systemImage: "pencil")
            }
            Button {
                UIPasteboard.general.string = file.accountEmail
            } label: {
                Label("Copy Apple ID đã tải (\(file.accountEmail))", systemImage: "person.badge.key")
            }
            Button(role: .destructive) {
                service.deleteDownloadedFile(file)
            } label: {
                Label("Xóa file", systemImage: "trash")
            }
        }
    }

    private var selectionActionBar: some View {
        let count = selectedFiles.count
        let barContent = HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Đã chọn \(count) file")
                    .font(.subheadline)
                    .fontWeight(.semibold)
                Text(ByteCountFormatter.string(fromByteCount: selectedStorageBytes, countStyle: .file))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer(minLength: 8)

            Button {
                shareItems = IdentifiableShareItems(urls: selectedFiles.map(\.url))
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "square.and.arrow.up")
                    Text("Chia sẻ")
                }
                .font(.caption.weight(.bold))
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(count == 0 ? 0.08 : 0.16))
                .foregroundColor(count == 0 ? .secondary : .accentColor)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(count == 0)

            Button {
                confirmDeleteSelected = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "trash.fill")
                    Text("Xóa")
                }
                .font(.caption.weight(.bold))
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .background(Color.red.opacity(count == 0 ? 0.08 : 0.16))
                .foregroundColor(count == 0 ? .secondary : .red)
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

    private func stageLabel(_ stage: String) -> String {
        switch stage {
        case "queued": return "Đang chờ trong hàng đợi..."
        case "preparing": return "Đang chuẩn bị..."
        case "acquiring_license": return "Đang nhận bản quyền miễn phí..."
        case "downloading": return "Đang tải xuống..."
        case "paused": return "Đã tạm dừng"
        case "patching_sinf": return "Đang đóng gói SINF..."
        case "completed": return "Hoàn tất"
        default: return stage
        }
    }
}

private struct IdentifiableShareItems: Identifiable {
    let id = UUID()
    let urls: [URL]
}

private struct ShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private struct IPAInstallerSheet: View {
    @EnvironmentObject private var service: IPAToolService
    @Environment(\.dismiss) private var dismiss

    let file: DownloadedIPA

    @State private var session: InstallSession?
    @State private var isStarting = true
    @State private var errorMessage: String?
    @AppStorage("otaUseLocalHTTPS") private var useLocalHTTPSMode = false

    private func infoRow(title: String, value: String, bold: Bool = false) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundColor(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(.subheadline)
                .fontWeight(bold ? .semibold : .regular)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    var body: some View {
        NavigationView {
            ZStack {
                AppTheme.groupedBackground
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        packageInfoCard
                        statusAndActionsSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("Cài đặt vào máy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") {
                        dismiss()
                    }
                }
            }
            .task {
                await service.refreshLocalCATrustState()
                await startServer()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                Task {
                    await service.refreshLocalCATrustState()
                }
            }
            .onDisappear {
                service.stopIPAInstaller()
            }
        }
    }

    private var packageInfoCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            ModernSectionHeader(title: "Thông tin gói .ipa")

            ModernCard(padding: 0, cornerRadius: 16) {
                VStack(spacing: 0) {
                    if let session {
                        infoRow(title: "Ứng dụng", value: session.appName, bold: true)
                        Divider().padding(.leading, 14)
                        infoRow(title: "Bundle ID", value: session.bundleId)
                        Divider().padding(.leading, 14)
                        infoRow(title: "Phiên bản", value: "v\(session.version)")
                        Divider().padding(.leading, 14)
                    } else {
                        infoRow(title: "Tên file", value: file.name, bold: true)
                        Divider().padding(.leading, 14)
                    }
                    infoRow(title: "Dung lượng", value: file.formattedSize)
                    if let minOS = session?.minimumOsVersion?.trimmingCharacters(in: .whitespacesAndNewlines), !minOS.isEmpty {
                        Divider().padding(.leading, 14)
                        infoRow(title: "Yêu cầu iOS", value: "iOS \(minOS) trở lên")
                    }
                    Divider().padding(.leading, 14)
                    infoRow(title: "Apple ID bản quyền", value: file.accountEmail)
                    Divider().padding(.leading, 14)
                    infoRow(
                        title: "Chế độ OTA",
                        value: useLocalHTTPSMode
                            ? "HTTPS Cục bộ (\(session?.httpsHost ?? "Offline"))"
                            : "Trực tiếp"
                    )
                }
            }
        }
    }

    private var statusAndActionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            ModernSectionHeader(title: "Trạng thái cài đặt OTA")

            if isStarting {
                ModernCard(padding: 18, cornerRadius: 16) {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Đang khởi tạo máy chủ cài đặt cục bộ...")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                }
            } else if let errorMessage {
                ModernCard(padding: 16, cornerRadius: 16) {
                    HStack(spacing: 10) {
                        ModernIconBadge(systemName: "exclamationmark.triangle.fill", gradient: AppTheme.coralGradient, size: 32, cornerRadius: 9)
                        Text(errorMessage)
                            .foregroundColor(.red)
                            .font(.subheadline)
                        Spacer()
                    }
                }
            } else if let session {
                if useLocalHTTPSMode && service.localCATrustState != .trusted {
                    ModernCard(padding: 14, cornerRadius: 16) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                ModernIconBadge(systemName: "exclamationmark.shield.fill", gradient: AppTheme.amberGradient, size: 32, cornerRadius: 9)
                                Text(service.localCATrustState.title)
                                    .font(.subheadline)
                                    .fontWeight(.semibold)
                                    .foregroundColor(.orange)
                            }
                            Text("Hãy cài hồ sơ chứng chỉ CA cục bộ và bật Tin cậy trong Cài đặt > Cài đặt chung > Giới thiệu > Cài đặt tin cậy chứng chỉ để dùng chế độ HTTPS Cục bộ.")
                                .font(.caption)
                                .foregroundColor(.secondary)

                            Button {
                                if let url = URL(string: session.caCertUrl) {
                                    UIApplication.shared.open(url)
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.down.doc.fill")
                                    Text("Tải chứng chỉ CA cục bộ qua Safari")
                                }
                            }
                            .buttonStyle(ModernSecondaryButtonStyle())
                        }
                    }
                }

                if useLocalHTTPSMode, let tlsDiag = service.installTLSDiagnostic {
                    ModernCard(padding: 14, cornerRadius: 16) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.shield.fill")
                                    .foregroundColor(.red)
                                Text("Chẩn đoán TLS cục bộ")
                                    .font(.subheadline)
                                    .fontWeight(.semibold)
                                    .foregroundColor(.red)
                            }
                            Text(tlsDiag)
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Button {
                                useLocalHTTPSMode = false
                                service.installTLSDiagnostic = nil
                                triggerITMSInstall(session: session)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "bolt.fill")
                                    Text("Chuyển sang Chế độ Trực tiếp & Cài ngay")
                                }
                            }
                            .buttonStyle(ModernPrimaryButtonStyle())
                        }
                    }
                }

                ModernCard(padding: 16, cornerRadius: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 12) {
                            ModernIconBadge(systemName: statusIcon, gradient: statusGradient, size: 42, cornerRadius: 12)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(statusTitle)
                                    .font(.subheadline)
                                    .fontWeight(.semibold)
                                Text(statusSubtitle)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Spacer(minLength: 0)
                        }

                        if service.installStage == "sending_payload" || service.installStage == "completed" {
                            VStack(spacing: 6) {
                                ProgressView(value: min(max(service.installPercent, 0), 1))
                                    .tint(service.installStage == "completed" ? .green : .accentColor)
                                HStack {
                                    Text("\(Int(min(max(service.installPercent, 0), 1) * 100))%")
                                        .font(.caption)
                                        .fontWeight(.bold)
                                        .foregroundColor(service.installStage == "completed" ? .green : .accentColor)
                                    Spacer()
                                    Text("\(ByteCountFormatter.string(fromByteCount: service.installSentBytes, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: max(service.installTotalBytes, session.fileSize), countStyle: .file))")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }

                        LiquidGlassGroup(spacing: 10) {
                            VStack(spacing: 10) {
                                Button {
                                    triggerITMSInstall(session: session)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "arrow.down.app.fill")
                                        Text("Hiện hộp thoại Cài đặt iOS")
                                    }
                                }
                                .buttonStyle(ModernPrimaryButtonStyle())

                                Button {
                                    let urlStr: String
                                    if useLocalHTTPSMode {
                                        let host = session.httpsHost ?? "app.localtest.me"
                                        urlStr = "https://\(host):\(session.httpsPort)/install?mode=local"
                                    } else {
                                        urlStr = session.safariInstallUrl
                                    }
                                    DebugLogger.log("OTA opening Safari URL: \(urlStr)")
                                    if let url = URL(string: urlStr) {
                                        UIApplication.shared.open(url)
                                    }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "safari.fill")
                                        Text("Mở trang cài đặt qua trình duyệt Safari")
                                    }
                                }
                                .buttonStyle(ModernSecondaryButtonStyle())
                            }
                        }
                    }
                }
            }

            Text("Sau khi bấm 'Cài đặt' trên hộp thoại hệ thống iOS, bạn có thể ra màn hình chính để xem ứng dụng được cài đặt (giữ IPA Downloader chạy ngầm, không vuốt tắt app cho đến khi cài xong). Có thể đổi phương thức cài đặt trong tab Tài khoản.")
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.horizontal, 6)
        }
    }

    private var statusIcon: String {
        switch service.installStage {
        case "ready": return "iphone.and.arrow.forward"
        case "sending_manifest": return "doc.badge.gearshape"
        case "sending_payload": return "arrow.up.doc.fill"
        case "completed": return "checkmark.seal.fill"
        default: return "iphone.and.arrow.forward"
        }
    }

    private var statusGradient: LinearGradient {
        switch service.installStage {
        case "completed": return AppTheme.emeraldGradient
        case "sending_payload", "sending_manifest": return AppTheme.primaryGradient
        default: return AppTheme.amberGradient
        }
    }

    private var statusTitle: String {
        switch service.installStage {
        case "ready":
            return "Sẵn sàng cài đặt"
        case "sending_manifest":
            return "Đã gửi Manifest cho iOS..."
        case "sending_payload":
            return "Đang truyền gói .ipa vào hệ thống iOS..."
        case "completed":
            return "Đã truyền xong gói .ipa!"
        default:
            return service.installStage
        }
    }

    private var statusSubtitle: String {
        switch service.installStage {
        case "ready":
            return "Nhấn 'Cài đặt' trên hộp thoại hệ thống iOS để bắt đầu."
        case "sending_manifest":
            return "Hệ thống iOS đang xác thực thông tin gói cài đặt."
        case "sending_payload":
            return "Giữ ứng dụng chạy (hoặc thoát ra màn hình chính theo dõi, không vuốt đóng app)."
        case "completed":
            return "iOS đang tiến hành giải nén và cài đặt ứng dụng ngoài màn hình chính."
        default:
            return ""
        }
    }

    private func startServer() async {
        isStarting = true
        errorMessage = nil
        do {
            let started = try await service.startIPAInstaller(for: file)
            session = started
            isStarting = false
            if useLocalHTTPSMode {
                if service.localCATrustState == .trusted {
                    let host = started.httpsHost ?? "app.localtest.me"
                    if let diagErr = await service.verifyLocalHTTPSLoopback(host: host, httpsPort: started.httpsPort) {
                        service.installTLSDiagnostic = diagErr
                        if let fallbackStr = started.localHttpsFallbackItmsUrl,
                           let fallbackURL = URL(string: fallbackStr) {
                            await UIApplication.shared.open(fallbackURL)
                            return
                        }
                    }
                    triggerITMSInstall(session: started)
                }
            } else {
                triggerITMSInstall(session: started)
            }
        } catch {
            errorMessage = error.localizedDescription
            isStarting = false
        }
    }

    private func triggerITMSInstall(session: InstallSession) {
        let target = useLocalHTTPSMode ? session.localHttpsItmsUrl : session.directItmsUrl
        DebugLogger.log("OTA opening ITMS URL: \(target)")
        if let url = URL(string: target) {
            UIApplication.shared.open(url, options: [:]) { success in
                DebugLogger.log("OTA open ITMS result: \(success)")
            }
        }
    }
}

private struct IPADocumentPicker: UIViewControllerRepresentable {
    let onPick: ([URL]) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: ([URL]) -> Void

        init(onPick: @escaping ([URL]) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            onPick(urls)
        }
    }
}

import Foundation
import SwiftUI
import UIKit
import CryptoKit
import Darwin
import Security
import Ipatoolbridge

@MainActor
final class IPAToolService: ObservableObject {
    @Published var accounts: [AppleAccount] = []
    @Published var selectedAccountId: String?
    @Published var activeDownloads: [ActiveDownload] = []
    @Published var downloadedFiles: [DownloadedIPA] = []
    @Published var ipaMetaCache: [URL: IPAPackageMeta] = [:]
    @Published var ownedAppsByAccount: [String: CachedOwnedApps] = [:]
    @Published var isLoadingOwnedApps: Bool = false
    @Published var isLoadingMoreOwnedApps: Bool = false
    @Published var ownedAppsError: String?
    var undoDeleteBanner: UndoDeleteBanner?
    @Published var activeToast: AppToastBanner?
    @Published var isBottomSelectionBarVisible: Bool = false
    @Published var activeInstallSession: InstallSession?
    @Published var isCACertServerRunning: Bool = false
    @Published var localCATrustState: LocalCACertTrustState = .notInstalled
    @Published var installStage: String = "ready"
    @Published var installTLSDiagnostic: String?
    @Published var installSentBytes: Int64 = 0
    @Published var installTotalBytes: Int64 = 0
    @Published var installPercent: Double = 0
    @Published var initError: String?
    @Published var pendingFileToInstall: DownloadedIPA?
    @Published var pendingBackupImportURL: URL?
    @Published var vaultStorageMode: VaultKeyStorageMode = .iosKeychain
    @Published var corruptedAccountIDs: [String] = []

    private var client: IpatoolbridgeClient?
    private var vaultKeyHex: String = ""
    // Concurrent queue so long-running downloads never block search, login, or version lookups.
    private let workQueue = DispatchQueue(label: "com.ipadl.ipatool.work", qos: .userInitiated, attributes: .concurrent)
    // Serial utility queue so background IPA unzipping/inspection never spikes CPU or I/O.
    private let ipaMetaQueue = DispatchQueue(label: "com.ipadl.ipatool.ipameta", qos: .utility)
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()
    private var baseDirURL: URL?
    private var versionMetadataCache: [String: VersionMetadata] = [:]
    private var versionCacheFileURL: URL?
    private var downloadsQueueFileURL: URL?
    private var loadingIPAMetaURLs: Set<URL> = []
    private var activeAttemptIDs: [String: String] = [:]
    private var pendingUndoBatch: PendingDeleteBatch?
    private var pendingUndoToastID: UUID?
    private var undoCommitTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?
    private var isRuntimePrepared = false
    private var prepareTask: Task<Void, Error>?
    private let maxConcurrentDownloads = 2
    private var lastQueuePersistTime = Date.distantPast

    var selectedAccount: AppleAccount? {
        if let id = selectedAccountId, let match = accounts.first(where: { $0.id == id }) {
            return match
        }
        return accounts.first
    }

    var downloadsDirectory: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("IPAs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    init() {
        do {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            let baseDir = appSupport.appendingPathComponent("IPADownloaderCore", isDirectory: true)
            try FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
            self.baseDirURL = baseDir
            AccountVaultKeyManager.protectCoreDirectories(baseDir: baseDir)

            let vaultResolution = AccountVaultKeyManager.loadOrCreateMasterKey(baseDir: baseDir)
            self.vaultKeyHex = vaultResolution.hexKey
            self.vaultStorageMode = vaultResolution.mode

            let staleTrash = FileManager.default.temporaryDirectory.appendingPathComponent("undo_trash", isDirectory: true)
            try? FileManager.default.removeItem(at: staleTrash)

            let cacheFile = baseDir.appendingPathComponent("version_metadata_cache.json")
            self.versionCacheFileURL = cacheFile
            if let data = try? Data(contentsOf: cacheFile),
               let cached = try? decoder.decode([String: VersionMetadata].self, from: data) {
                self.versionMetadataCache = cached
            }

            let queueFile = baseDir.appendingPathComponent("downloads_queue.json")
            self.downloadsQueueFileURL = queueFile

            // Ensure HOME and TMPDIR exist before Go's runtime/stdlib cache lookups when launched via debugserver.
            setenv("HOME", baseDir.path, 1)
            if getenv("TMPDIR") == nil {
                setenv("TMPDIR", FileManager.default.temporaryDirectory.path, 1)
            }

            var err: NSError?
            guard let initialized = IpatoolbridgeNewClientWithKey(baseDir.path, vaultResolution.hexKey, &err) else {
                throw err ?? NSError(domain: "IPADownloader", code: -1, userInfo: [NSLocalizedDescriptionKey: "Failed to initialize Go core"])
            }
            self.client = initialized
            _ = self.downloadsDirectory
            restoreDownloadsQueue()

            NotificationCenter.default.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.persistDownloadsQueue()
                }
            }

            Task {
                await refreshAccounts()
                refreshDownloadedFiles()
                await refreshLocalCATrustState()
                await prepareRuntimeIfNeeded()
            }
        } catch {
            self.initError = error.localizedDescription
        }
    }

    private func ensureRuntimePrepared() async throws {
        if isRuntimePrepared { return }
        guard let client else {
            throw NSError(domain: "IPADownloader", code: -1, userInfo: [NSLocalizedDescriptionKey: "Core not initialized"])
        }
        if let existing = prepareTask {
            try await existing.value
            return
        }
        let task = Task<Void, Error> { [weak self] in
            guard let self else { return }
            DebugLogger.log("prepare() start")
            try await self.runBlocking {
                try client.prepare()
            }
            self.isRuntimePrepared = true
            DebugLogger.log("prepare() done")
        }
        prepareTask = task
        do {
            try await task.value
            prepareTask = nil
        } catch {
            prepareTask = nil
            DebugLogger.log("prepare() error: \(error.localizedDescription)")
            throw error
        }
    }

    private func prepareRuntimeIfNeeded() async {
        try? await ensureRuntimePrepared()
    }

    // MARK: - Accounts

    func refreshAccounts() async {
        guard let client else { return }
        do {
            let json = try await runBridge { errPtr in
                client.listAccounts(errPtr)
            }
            let list = try decoder.decode([AppleAccount].self, from: Data(json.utf8))
            self.accounts = list.sorted { $0.email.lowercased() < $1.email.lowercased() }
            if selectedAccountId == nil || !accounts.contains(where: { $0.id == selectedAccountId }) {
                selectedAccountId = accounts.first?.id
            }
        } catch {
            self.accounts = []
        }

        if let corruptedJSON = try? await runBridge({ errPtr in
            client.listCorruptedAccounts(errPtr)
        }),
           let corrupted = try? decoder.decode([String].self, from: Data(corruptedJSON.utf8)) {
            self.corruptedAccountIDs = corrupted
        } else {
            self.corruptedAccountIDs = []
        }
    }

    func removeCorruptedAccountSessions() async {
        guard let client, !corruptedAccountIDs.isEmpty else { return }
        let ids = corruptedAccountIDs
        for id in ids {
            try? await runBlocking {
                try client.removeAccount(id)
            }
        }
        await refreshAccounts()
    }

    func login(email: String, password: String, authCode: String) async throws -> LoginResponse {
        guard let client else {
            throw NSError(domain: "IPADownloader", code: -1, userInfo: [NSLocalizedDescriptionKey: "Core not initialized"])
        }
        JITHelper.prepareStartupJITPoolIfNeeded()
        DebugLogger.log("login() start: JIT=\(JITHelper.isJITEnabled()) poolReady=\(JITHelper.isJITPoolReady()) flags=\(JITHelper.codeSigningFlagsHex()) has2FA=\(!authCode.isEmpty)")
        do {
            try await ensureRuntimePrepared()

            let json = try await runBridge { errPtr in
                client.login(email, password: password, authCode: authCode, error: errPtr)
            }
            let response = try decoder.decode(LoginResponse.self, from: Data(json.utf8))
            DebugLogger.log("login() done: success=\(response.success) authCodeRequired=\(response.authCodeRequired)")
            if response.success {
                await refreshAccounts()
                if let acc = response.account {
                    selectedAccountId = acc.id
                }
            }
            return response
        } catch {
            DebugLogger.log("login() error: \(error.localizedDescription)")
            let lower = error.localizedDescription.lowercased()
            if lower.contains("badlogin") || lower.contains("invalid credentials") || lower.contains("incorrect") || lower.contains("wrong password") || lower.contains("password is incorrect") {
                throw NSError(domain: "IPADownloader", code: -3, userInfo: [NSLocalizedDescriptionKey: "Hãy kiểm tra lại email hoặc mật khẩu và thử lại."])
            }
            throw error
        }
    }

    func removeAccount(_ account: AppleAccount) async throws {
        guard let client else { return }
        try await runBlocking {
            try client.removeAccount(account.id)
        }
        await refreshAccounts()
    }

    // MARK: - Encrypted Account Backup & Migration (.ipadlbackup)

    private static let backupMagicHeader = Data("IPADLBAK1".utf8)

    func stageIncomingAccountBackup(url: URL) {
        let fm = FileManager.default
        let hasScope = url.startAccessingSecurityScopedResource()
        defer {
            if hasScope {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let stagingDir = fm.temporaryDirectory.appendingPathComponent("backup_import", isDirectory: true)
        try? fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        let stagedURL = stagingDir.appendingPathComponent(url.lastPathComponent)
        if url.resolvingSymlinksInPath().standardizedFileURL != stagedURL.resolvingSymlinksInPath().standardizedFileURL {
            try? fm.removeItem(at: stagedURL)
            do {
                try fm.copyItem(at: url, to: stagedURL)
            } catch {
                DebugLogger.log("stageIncomingAccountBackup error: \(error.localizedDescription)")
                showToast(
                    kind: .info,
                    icon: "exclamationmark.triangle.fill",
                    title: "Không thể mở file sao lưu",
                    subtitle: error.localizedDescription
                )
                return
            }
        }
        pendingBackupImportURL = stagedURL
    }

    func exportAccountsBackup(password: String, includePasswords: Bool) throws -> URL {
        guard let baseDirURL, let client else {
            throw NSError(domain: "IPADownloader", code: -1, userInfo: [NSLocalizedDescriptionKey: "Core not initialized"])
        }
        guard !accounts.isEmpty else {
            throw NSError(domain: "IPADownloader", code: -10, userInfo: [NSLocalizedDescriptionKey: "Chưa có tài khoản Apple ID nào để sao lưu."])
        }
        guard password.count >= 4 else {
            throw NSError(domain: "IPADownloader", code: -11, userInfo: [NSLocalizedDescriptionKey: "Mật khẩu bảo vệ cần tối thiểu 4 ký tự."])
        }

        let fm = FileManager.default
        let macURL = baseDirURL.appendingPathComponent("device_mac.txt")
        let deviceMac = (try? String(contentsOf: macURL, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var entries: [AccountBackupEntry] = []
        for account in accounts {
            var exportErr: NSError?
            let rawJSON = client.exportAccountRawFiles(account.id, error: &exportErr)
            guard exportErr == nil,
                  let rawPayload = try? decoder.decode(AccountRawFilesPayload.self, from: Data(rawJSON.utf8)),
                  let rawKeychain = Data(base64Encoded: rawPayload.keychainB64),
                  !rawKeychain.isEmpty else {
                continue
            }
            let exportedKeychain = includePasswords ? rawKeychain : Self.stripPasswordsFromKeychainJSON(rawKeychain)
            let cookiesData = rawPayload.cookiesB64.flatMap { Data(base64Encoded: $0) }
            let ownedCacheData = ownedAppsCacheURL(for: account.id).flatMap { try? Data(contentsOf: $0) }

            entries.append(
                AccountBackupEntry(
                    id: account.id,
                    email: account.email,
                    keychainData: exportedKeychain,
                    cookiesData: cookiesData,
                    ownedAppsCacheData: ownedCacheData
                )
            )
        }

        guard !entries.isEmpty else {
            throw NSError(domain: "IPADownloader", code: -12, userInfo: [NSLocalizedDescriptionKey: "Không tìm thấy dữ liệu phiên đăng nhập hợp lệ."])
        }

        let payload = AccountBackupPayload(
            version: 1,
            createdAt: Date(),
            deviceMac: (deviceMac?.isEmpty == false) ? deviceMac : nil,
            accounts: entries
        )

        let backupEncoder = JSONEncoder()
        backupEncoder.dateEncodingStrategy = .iso8601
        let plainData = try backupEncoder.encode(payload)

        var salt = Data(count: 16)
        let saltStatus = salt.withUnsafeMutableBytes { buf in
            SecRandomCopyBytes(kSecRandomDefault, 16, buf.baseAddress!)
        }
        guard saltStatus == errSecSuccess else {
            throw NSError(domain: "IPADownloader", code: -13, userInfo: [NSLocalizedDescriptionKey: "Không thể tạo khóa mã hóa ngẫu nhiên."])
        }

        let key = Self.deriveBackupKey(password: password, salt: salt)
        let sealed = try AES.GCM.seal(plainData, using: key)
        guard let combined = sealed.combined else {
            throw NSError(domain: "IPADownloader", code: -14, userInfo: [NSLocalizedDescriptionKey: "Không thể đóng gói dữ liệu mã hóa."])
        }

        var blob = Data(capacity: Self.backupMagicHeader.count + salt.count + combined.count)
        blob.append(Self.backupMagicHeader)
        blob.append(salt)
        blob.append(combined)

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd_HHmm"
        let fileName = "IPADownloader_Accounts_\(dateFormatter.string(from: Date())).ipadlbackup"
        let exportDir = fm.temporaryDirectory.appendingPathComponent("backup_export", isDirectory: true)
        try? fm.createDirectory(at: exportDir, withIntermediateDirectories: true)
        let outputURL = exportDir.appendingPathComponent(fileName)
        try? fm.removeItem(at: outputURL)
        try blob.write(to: outputURL, options: .atomic)
        return outputURL
    }

    func importAccountsBackup(from url: URL, password: String, syncDeviceIdentity: Bool = true) async throws -> Int {
        guard let baseDirURL else {
            throw NSError(domain: "IPADownloader", code: -1, userInfo: [NSLocalizedDescriptionKey: "Core not initialized"])
        }
        guard activeAttemptIDs.isEmpty else {
            throw NSError(domain: "IPADownloader", code: -15, userInfo: [NSLocalizedDescriptionKey: "Vui lòng tạm dừng các lượt tải đang chạy trước khi nhập tài khoản."])
        }
        guard !password.isEmpty else {
            throw NSError(domain: "IPADownloader", code: -16, userInfo: [NSLocalizedDescriptionKey: "Vui lòng nhập mật khẩu giải mã."])
        }

        let fm = FileManager.default
        let hasScope = url.startAccessingSecurityScopedResource()
        defer {
            if hasScope {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let blob = try Data(contentsOf: url)
        let minSize = Self.backupMagicHeader.count + 16 + 28
        guard blob.count > minSize,
              blob.prefix(Self.backupMagicHeader.count) == Self.backupMagicHeader else {
            throw NSError(domain: "IPADownloader", code: -17, userInfo: [NSLocalizedDescriptionKey: "File không phải bản sao lưu tài khoản IPA Downloader hợp lệ."])
        }

        let saltStart = Self.backupMagicHeader.count
        let saltEnd = saltStart + 16
        let salt = blob[saltStart..<saltEnd]
        let combined = blob[saltEnd...]

        let key = Self.deriveBackupKey(password: password, salt: Data(salt))
        let plainData: Data
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            plainData = try AES.GCM.open(box, using: key)
        } catch {
            throw NSError(domain: "IPADownloader", code: -18, userInfo: [NSLocalizedDescriptionKey: "Mật khẩu giải mã không đúng hoặc file sao lưu bị hỏng."])
        }

        let backupDecoder = JSONDecoder()
        backupDecoder.dateDecodingStrategy = .iso8601
        let payload = try backupDecoder.decode(AccountBackupPayload.self, from: plainData)
        guard !payload.accounts.isEmpty else {
            throw NSError(domain: "IPADownloader", code: -19, userInfo: [NSLocalizedDescriptionKey: "Bản sao lưu không chứa tài khoản nào."])
        }

        if let mac = payload.deviceMac?.trimmingCharacters(in: .whitespacesAndNewlines),
           mac.count == 17,
           (syncDeviceIdentity || accounts.isEmpty) {
            let macURL = baseDirURL.appendingPathComponent("device_mac.txt")
            try mac.write(to: macURL, atomically: true, encoding: .utf8)
        }

        var err: NSError?
        guard let reinitialized = IpatoolbridgeNewClientWithKey(baseDirURL.path, vaultKeyHex, &err) else {
            throw err ?? NSError(domain: "IPADownloader", code: -1, userInfo: [NSLocalizedDescriptionKey: "Không thể nạp lại Go core sau khi nhập tài khoản."])
        }

        var importedCount = 0
        for entry in payload.accounts {
            let safeID = Self.sanitizeAccountFolderID(entry.id)
            guard !safeID.isEmpty, !entry.keychainData.isEmpty else { continue }

            let keychainB64 = entry.keychainData.base64EncodedString()
            let cookiesB64 = entry.cookiesData?.base64EncodedString() ?? ""
            try await runBlocking {
                try reinitialized.importAccountRawFiles(safeID, keychainB64: keychainB64, cookiesB64: cookiesB64)
            }

            if let ownedData = entry.ownedAppsCacheData,
               let ownedURL = ownedAppsCacheURL(for: safeID),
               !fm.fileExists(atPath: ownedURL.path) {
                try? ownedData.write(to: ownedURL, options: .atomic)
            }
            importedCount += 1
        }

        AccountVaultKeyManager.protectCoreDirectories(baseDir: baseDirURL)
        self.client = reinitialized
        self.isRuntimePrepared = false
        self.prepareTask = nil

        await refreshAccounts()
        Task {
            await prepareRuntimeIfNeeded()
        }
        return importedCount
    }

    private static func sanitizeAccountFolderID(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let scalars = raw.unicodeScalars.filter { allowed.contains($0) }
        return String(String.UnicodeScalarView(scalars))
    }

    private static func deriveBackupKey(password: String, salt: Data) -> SymmetricKey {
        var digestInput = Data(password.utf8)
        digestInput.append(salt)
        var current = Data(SHA256.hash(data: digestInput))
        for _ in 0..<10_000 {
            var roundData = Data(capacity: current.count + salt.count)
            roundData.append(current)
            roundData.append(salt)
            current = Data(SHA256.hash(data: roundData))
        }
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: current),
            salt: salt,
            info: Data("com.ipadl.account-backup.v1".utf8),
            outputByteCount: 32
        )
    }

    private static func stripPasswordsFromKeychainJSON(_ data: Data) -> Data {
        guard var outer = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] else {
            return data
        }
        var modified = false
        for (key, b64) in outer {
            guard let innerData = Data(base64Encoded: b64),
                  var innerDict = (try? JSONSerialization.jsonObject(with: innerData)) as? [String: Any] else {
                continue
            }
            let passwordKeys = innerDict.keys.filter { $0.lowercased() == "password" }
            guard !passwordKeys.isEmpty else { continue }
            for pwKey in passwordKeys {
                innerDict.removeValue(forKey: pwKey)
            }
            if let reencodedInner = try? JSONSerialization.data(withJSONObject: innerDict) {
                outer[key] = reencodedInner.base64EncodedString()
                modified = true
            }
        }
        guard modified,
              let updatedData = try? JSONSerialization.data(withJSONObject: outer, options: [.prettyPrinted]) else {
            return data
        }
        return updatedData
    }

    // MARK: - Search & Lookup

    func lookup(bundleId: String = "", appId: Int64 = 0, storefrontId: String, platform: String = "iphone") async throws -> AppItem {
        guard let client else {
            throw NSError(domain: "IPADownloader", code: -1, userInfo: [NSLocalizedDescriptionKey: "Core not initialized"])
        }
        guard let account = selectedAccount else {
            throw NSError(domain: "IPADownloader", code: -2, userInfo: [NSLocalizedDescriptionKey: "Vui lòng đăng nhập Apple ID trước."])
        }
        let json = try await runBridge { errPtr in
            client.lookup(account.id, bundleID: bundleId, appID: appId, storefrontOverride: storefrontId, platformName: platform, error: errPtr)
        }
        return try decoder.decode(AppItem.self, from: Data(json.utf8))
    }

    private static func extractAppIDFromURLOrNumber(_ raw: String) -> Int64? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = Int64(trimmed), direct > 0 {
            return direct
        }
        // Match App Store URLs like https://apps.apple.com/vn/app/spotify/id324684580
        if let range = trimmed.range(of: #"id(\d{5,15})"#, options: .regularExpression) {
            let digits = trimmed[range].dropFirst(2)
            return Int64(digits)
        }
        return nil
    }

    private static func looksLikeBundleID(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(" "), !trimmed.hasPrefix("http"), trimmed.contains(".") else {
            return false
        }
        let parts = trimmed.split(separator: ".")
        return parts.count >= 2 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        }
    }

    func search(term: String, storefrontId: String, platform: String = "iphone", limit: Int = 25) async throws -> [AppItem] {
        guard client != nil else {
            throw NSError(domain: "IPADownloader", code: -1, userInfo: [NSLocalizedDescriptionKey: "Core not initialized"])
        }
        guard let account = selectedAccount else {
            throw NSError(domain: "IPADownloader", code: -2, userInfo: [NSLocalizedDescriptionKey: "Vui lòng đăng nhập Apple ID trước."])
        }

        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)

        // 1. Direct App Store link or numeric App ID lookup
        if let appId = Self.extractAppIDFromURLOrNumber(trimmed) {
            if let exact = try? await lookup(appId: appId, storefrontId: storefrontId, platform: platform) {
                if trimmed.lowercased().contains("apple.com") {
                    return [exact]
                }
                let searchResults = (try? await rawSearch(accountId: account.id, term: trimmed, storefrontId: storefrontId, platform: platform, limit: limit)) ?? []
                return [exact] + searchResults.filter { $0.id != exact.id }
            }
        }

        // 2. Direct Bundle ID lookup (e.g. com.spotify.client) + fallback search
        if Self.looksLikeBundleID(trimmed) {
            if let exact = try? await lookup(bundleId: trimmed, storefrontId: storefrontId, platform: platform) {
                let searchResults = (try? await rawSearch(accountId: account.id, term: trimmed, storefrontId: storefrontId, platform: platform, limit: limit)) ?? []
                return [exact] + searchResults.filter { $0.id != exact.id }
            }
        }

        return try await rawSearch(accountId: account.id, term: trimmed, storefrontId: storefrontId, platform: platform, limit: limit)
    }

    private func rawSearch(accountId: String, term: String, storefrontId: String, platform: String, limit: Int) async throws -> [AppItem] {
        guard let client else {
            throw NSError(domain: "IPADownloader", code: -1, userInfo: [NSLocalizedDescriptionKey: "Core not initialized"])
        }
        let json = try await runBridge { errPtr in
            client.search(accountId, term: term, storefrontOverride: storefrontId, platformName: platform, limit: limit, error: errPtr)
        }
        return try decoder.decode([AppItem].self, from: Data(json.utf8))
    }

    // MARK: - Version History

    private func versionCacheKey(appId: Int64, versionId: String, platform: String) -> String {
        "\(appId)_\(platform)_\(versionId)"
    }

    func cachedVersionMetadata(appId: Int64, versionId: String, platform: String = "iphone") -> VersionMetadata? {
        versionMetadataCache[versionCacheKey(appId: appId, versionId: versionId, platform: platform)]
    }

    func cacheVersionMetadata(_ meta: VersionMetadata, appId: Int64, platform: String = "iphone") {
        let key = versionCacheKey(appId: appId, versionId: meta.versionId, platform: platform)
        versionMetadataCache[key] = meta
        saveVersionMetadataCacheToDisk()
    }

    private func saveVersionMetadataCacheToDisk() {
        guard let url = versionCacheFileURL,
              let data = try? encoder.encode(versionMetadataCache) else {
            return
        }
        try? data.write(to: url, options: .atomic)
    }

    /// Queries the public version history index (1 anonymous GET request, 0 requests to Apple)
    /// to map External Version IDs -> vX.Y.Z and release dates instantly without triggering
    /// Apple's volumeStoreDownloadProduct rate limits.
    func fetchPublicVersionDirectory(appId: Int64, platform: String = "iphone") async -> (ordered: [VersionMetadata], map: [String: VersionMetadata]) {
        guard let url = URL(string: "https://apis.bilin.eu.org/history/\(appId)") else {
            return ([], [:])
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let httpResp = response as? HTTPURLResponse, httpResp.statusCode == 200 else {
                return ([], [:])
            }
            let decoded = try decoder.decode(PublicVersionHistoryResponse.self, from: data)
            var ordered: [VersionMetadata] = []
            var mapped: [String: VersionMetadata] = [:]
            for item in decoded.data ?? [] {
                guard !item.versionIdString.isEmpty, !item.bundleVersion.isEmpty else { continue }
                let meta = VersionMetadata(
                    versionId: item.versionIdString,
                    displayVersion: item.bundleVersion,
                    releaseDate: item.createdAt
                )
                if mapped[meta.versionId] == nil {
                    ordered.append(meta)
                }
                mapped[meta.versionId] = meta
                let key = versionCacheKey(appId: appId, versionId: meta.versionId, platform: platform)
                versionMetadataCache[key] = meta
            }
            if !mapped.isEmpty {
                saveVersionMetadataCacheToDisk()
            }
            return (ordered, mapped)
        } catch {
            return ([], [:])
        }
    }

    var hasActiveDownloads: Bool {
        activeDownloads.contains { $0.isRunning } || activeInstallSession != nil || isCACertServerRunning
    }

    func listVersions(for app: AppItem, platform: String = "iphone", purchaseIfNeeded: Bool = false) async throws -> VersionHistory {
        guard let client else {
            throw NSError(domain: "IPADownloader", code: -1, userInfo: [NSLocalizedDescriptionKey: "Core not initialized"])
        }
        guard let account = selectedAccount else {
            throw NSError(domain: "IPADownloader", code: -2, userInfo: [NSLocalizedDescriptionKey: "Vui lòng đăng nhập Apple ID trước."])
        }
        JITHelper.prepareStartupJITPoolIfNeeded()
        try await ensureRuntimePrepared()
        let json = try await runBridge { errPtr in
            client.listVersions(account.id, appID: app.id, bundleID: app.bundleId, price: app.price, platformName: platform, purchaseIfNeeded: purchaseIfNeeded, error: errPtr)
        }
        let history = try decoder.decode(VersionHistory.self, from: Data(json.utf8))
        if !history.latestVersionId.isEmpty && !app.version.isEmpty &&
            cachedVersionMetadata(appId: app.id, versionId: history.latestVersionId, platform: platform) == nil {
            let latestMeta = VersionMetadata(versionId: history.latestVersionId, displayVersion: app.version, releaseDate: nil)
            cacheVersionMetadata(latestMeta, appId: app.id, platform: platform)
        }
        return history
    }

    func versionMetadata(for app: AppItem, versionId: String, platform: String = "iphone") async throws -> VersionMetadata {
        if let cached = cachedVersionMetadata(appId: app.id, versionId: versionId, platform: platform),
           cached.releaseDate != nil {
            return cached
        }
        guard let client else {
            throw NSError(domain: "IPADownloader", code: -1, userInfo: [NSLocalizedDescriptionKey: "Core not initialized"])
        }
        guard let account = selectedAccount else {
            throw NSError(domain: "IPADownloader", code: -2, userInfo: [NSLocalizedDescriptionKey: "Vui lòng đăng nhập Apple ID trước."])
        }
        JITHelper.prepareStartupJITPoolIfNeeded()
        try await ensureRuntimePrepared()
        let json = try await runBridge { errPtr in
            client.getVersionMetadata(account.id, appID: app.id, bundleID: app.bundleId, versionID: versionId, platformName: platform, error: errPtr)
        }
        let meta = try decoder.decode(VersionMetadata.self, from: Data(json.utf8))
        cacheVersionMetadata(meta, appId: app.id, platform: platform)
        return meta
    }

    // MARK: - Downloads

    static let uncategorizedAccountLabel = "Chưa phân loại"
    static let importedAccountLabel = "Đã nhập từ máy"

    private static func sanitizeFolderName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return uncategorizedAccountLabel }
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>")
        let cleaned = trimmed.components(separatedBy: forbidden).joined(separator: "_")
        return cleaned.isEmpty ? uncategorizedAccountLabel : cleaned
    }

    func accountDownloadDirectory(for accountEmail: String) -> URL {
        let folderName = Self.sanitizeFolderName(accountEmail)
        let dir = downloadsDirectory.appendingPathComponent(folderName, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func matchesDownloadTarget(
        _ item: ActiveDownload,
        appID: Int64,
        accountID: String,
        platform: String,
        externalVersionId: String,
        versionLabel: String
    ) -> Bool {
        guard item.app.id == appID,
              item.accountId == accountID,
              item.platform == platform else {
            return false
        }
        if !externalVersionId.isEmpty && !item.externalVersionId.isEmpty {
            return item.externalVersionId == externalVersionId
        }
        return item.externalVersionId == externalVersionId && item.versionLabel == versionLabel
    }

    func startDownload(app: AppItem, externalVersionId: String = "", versionLabel: String = "Latest", platform: String = "iphone", accountOverride: AppleAccount? = nil) {
        guard client != nil, let account = accountOverride ?? selectedAccount else { return }

        if let existing = activeDownloads.first(where: { item in
            !item.isCompleted && matchesDownloadTarget(
                item,
                appID: app.id,
                accountID: account.id,
                platform: platform,
                externalVersionId: externalVersionId,
                versionLabel: versionLabel
            )
        }) {
            if existing.isPaused {
                resumeDownload(id: existing.id)
            } else if existing.isFailed {
                retryDownload(id: existing.id)
            }
            return
        }

        activeDownloads.removeAll { item in
            item.isCompleted && matchesDownloadTarget(
                item,
                appID: app.id,
                accountID: account.id,
                platform: platform,
                externalVersionId: externalVersionId,
                versionLabel: versionLabel
            )
        }

        let downloadId = UUID().uuidString
        let item = ActiveDownload(
            id: downloadId,
            app: app,
            externalVersionId: externalVersionId,
            versionLabel: versionLabel,
            platform: platform,
            accountId: account.id,
            accountEmail: account.email,
            totalBytes: max(0, app.fileSizeBytes ?? 0)
        )
        activeDownloads.insert(item, at: 0)
        enqueueOrExecuteDownload(downloadId: downloadId)
    }

    private func enqueueOrExecuteDownload(downloadId: String) {
        guard let idx = activeDownloads.firstIndex(where: { $0.id == downloadId }) else { return }
        let item = activeDownloads[idx]
        guard let account = accounts.first(where: { $0.id == item.accountId }) ?? selectedAccount else {
            var failedUpdated = item
            failedUpdated.state = .failed
            failedUpdated.stage = "failed"
            failedUpdated.errorMessage = "Không tìm thấy tài khoản Apple ID để tải."
            activeDownloads[idx] = failedUpdated
            persistDownloadsQueue()
            return
        }

        if activeAttemptIDs[downloadId] != nil {
            return
        }

        if activeAttemptIDs.count < maxConcurrentDownloads {
            var started = item
            if started.downloadedBytes > 0 && started.stage != "preparing" {
                started.state = .downloading
                started.stage = "downloading"
            } else if started.stage == "queued" {
                started.state = .preparing
                started.stage = "preparing"
            }
            started.speedBytesPerSec = 0
            started.errorMessage = nil
            activeDownloads[idx] = started
            persistDownloadsQueue()
            BackgroundDownloadManager.shared.updateActiveDownloadState(isActive: hasActiveDownloads)
            executeDownload(downloadId: downloadId, account: account)
        } else {
            var queued = item
            queued.state = .preparing
            queued.stage = "queued"
            queued.speedBytesPerSec = 0
            queued.errorMessage = nil
            activeDownloads[idx] = queued
            persistDownloadsQueue()
            BackgroundDownloadManager.shared.updateActiveDownloadState(isActive: hasActiveDownloads)
        }
    }

    private func scheduleNextQueuedDownloads() {
        guard client != nil else { return }
        while activeAttemptIDs.count < maxConcurrentDownloads {
            guard let nextItem = activeDownloads.reversed().first(where: { $0.isRunning && activeAttemptIDs[$0.id] == nil }) else {
                break
            }
            enqueueOrExecuteDownload(downloadId: nextItem.id)
            if activeAttemptIDs[nextItem.id] == nil,
               activeDownloads.first(where: { $0.id == nextItem.id })?.isRunning == true {
                break
            }
        }
    }

    func pauseDownload(id: String) {
        guard let idx = activeDownloads.firstIndex(where: { $0.id == id }),
              activeDownloads[idx].isRunning else {
            return
        }
        let item = activeDownloads[idx]
        let attemptId = activeAttemptIDs.removeValue(forKey: id)
        var updated = activeDownloads[idx]
        updated.state = .paused
        updated.stage = "paused"
        updated.speedBytesPerSec = 0
        updated.errorMessage = nil
        activeDownloads[idx] = updated
        persistDownloadsQueue()
        if let attemptId {
            client?.pauseDownload(attemptId)
        }
        scheduleNextQueuedDownloads()
        BackgroundDownloadManager.shared.updateActiveDownloadState(isActive: hasActiveDownloads)

        if let client {
            let outputDir = accountDownloadDirectory(for: item.accountEmail).path
            Task {
                let persisted = (try? await runBlocking {
                    client.getPartialDownloadBytes(outputDir, bundleID: item.bundleId, appID: item.app.id)
                }) ?? 0
                if let currentIdx = activeDownloads.firstIndex(where: { $0.id == id }),
                   activeDownloads[currentIdx].isPaused,
                   persisted > 0 {
                    var pausedUpdated = activeDownloads[currentIdx]
                    pausedUpdated.downloadedBytes = max(pausedUpdated.downloadedBytes, persisted)
                    let total = pausedUpdated.totalBytes
                    if total > 0 {
                        pausedUpdated.percent = min(1.0, Double(pausedUpdated.downloadedBytes) / Double(total))
                    }
                    activeDownloads[currentIdx] = pausedUpdated
                    persistDownloadsQueue()
                }
            }
        }
    }

    func resumeDownload(id: String) {
        guard let idx = activeDownloads.firstIndex(where: { $0.id == id }),
              activeDownloads[idx].isPaused else {
            return
        }
        let item = activeDownloads[idx]
        guard (accounts.first(where: { $0.id == item.accountId }) ?? selectedAccount) != nil else {
            var failedUpdated = activeDownloads[idx]
            failedUpdated.state = .failed
            failedUpdated.stage = "failed"
            failedUpdated.errorMessage = "Không tìm thấy tài khoản Apple ID để tiếp tục tải."
            activeDownloads[idx] = failedUpdated
            persistDownloadsQueue()
            return
        }
        var updated = activeDownloads[idx]
        if updated.downloadedBytes > 0 {
            updated.state = .downloading
            updated.stage = "downloading"
        } else {
            updated.state = .preparing
            updated.stage = "preparing"
        }
        updated.speedBytesPerSec = 0
        updated.errorMessage = nil
        activeDownloads[idx] = updated
        enqueueOrExecuteDownload(downloadId: id)
    }

    func retryDownload(id: String) {
        guard let idx = activeDownloads.firstIndex(where: { $0.id == id }),
              activeDownloads[idx].isFailed else {
            return
        }
        let item = activeDownloads[idx]
        guard (accounts.first(where: { $0.id == item.accountId }) ?? selectedAccount) != nil else {
            return
        }
        var updated = activeDownloads[idx]
        updated.state = .preparing
        updated.stage = "preparing"
        updated.speedBytesPerSec = 0
        updated.errorMessage = nil
        activeDownloads[idx] = updated
        enqueueOrExecuteDownload(downloadId: id)
    }

    func pauseAllDownloads() {
        let runningIds = activeDownloads.filter { $0.isRunning }.map(\.id)
        for id in runningIds {
            pauseDownload(id: id)
        }
    }

    func resumeAllDownloads() {
        let pausedIds = activeDownloads.filter { $0.isPaused }.map(\.id)
        for id in pausedIds {
            resumeDownload(id: id)
        }
    }

    private func executeDownload(downloadId: String, account: AppleAccount) {
        guard let client,
              let startIdx = activeDownloads.firstIndex(where: { $0.id == downloadId }) else {
            return
        }
        let item = activeDownloads[startIdx]
        let outputDir = accountDownloadDirectory(for: account.email).path
        let attemptId = UUID().uuidString
        activeAttemptIDs[downloadId] = attemptId

        let progressLock = NSLock()
        var lastSampleTime = Date()
        var lastSampleBytes = item.downloadedBytes
        var lastUIUpdateTime = Date.distantPast
        var lastStage = ""
        var lastReportedBytes: Int64 = -1
        var lastReportedTotal: Int64 = -1

        let listener = BridgeProgressListener { [weak self] _, downloaded, total, percent, stage in
            let now = Date()
            progressLock.lock()
            let dt = now.timeIntervalSince(lastSampleTime)
            var calculatedSpeed: Double?
            if dt >= 0.35 {
                let deltaBytes = max(0, downloaded - lastSampleBytes)
                calculatedSpeed = Double(deltaBytes) / dt
                lastSampleTime = now
                lastSampleBytes = downloaded
            }
            if stage == lastStage {
                if downloaded == lastReportedBytes && total == lastReportedTotal {
                    progressLock.unlock()
                    return
                }
                if stage == "downloading" && now.timeIntervalSince(lastUIUpdateTime) < 0.25 && (total <= 0 || downloaded < total) {
                    progressLock.unlock()
                    return
                }
            }
            lastUIUpdateTime = now
            lastStage = stage
            lastReportedBytes = downloaded
            lastReportedTotal = total
            progressLock.unlock()

            Task { @MainActor in
                guard let self,
                      self.activeAttemptIDs[downloadId] == attemptId,
                      let idx = self.activeDownloads.firstIndex(where: { $0.id == downloadId }) else { return }
                let existing = self.activeDownloads[idx]
                if existing.state == .paused || existing.state == .completed {
                    return
                }
                var updated = existing
                if downloaded > 0 {
                    updated.downloadedBytes = max(existing.downloadedBytes, downloaded)
                }
                if total > 0 {
                    updated.totalBytes = total
                }
                if let calculatedSpeed {
                    updated.speedBytesPerSec = stage == "downloading" ? calculatedSpeed : 0
                }
                if percent > 0 {
                    updated.percent = max(existing.percent, percent)
                } else if updated.totalBytes > 0 && updated.downloadedBytes > 0 {
                    updated.percent = min(1.0, Double(updated.downloadedBytes) / Double(updated.totalBytes))
                }
                updated.stage = stage
                switch stage {
                case "paused":
                    updated.state = .paused
                    updated.speedBytesPerSec = 0
                case "patching_sinf":
                    updated.state = .patching
                case "downloading":
                    updated.state = .downloading
                case "completed":
                    updated.state = .completed
                default:
                    if updated.state != .paused {
                        updated.state = .preparing
                    }
                }

                let changed = updated.state != existing.state
                    || updated.stage != existing.stage
                    || updated.downloadedBytes != existing.downloadedBytes
                    || updated.totalBytes != existing.totalBytes
                    || abs(updated.speedBytesPerSec - existing.speedBytesPerSec) >= 1.0
                    || abs(updated.percent - existing.percent) >= 0.002
                if changed {
                    self.activeDownloads[idx] = updated
                    let now = Date()
                    let gotFirstTotal = (existing.totalBytes <= 0 && updated.totalBytes > 0)
                    if gotFirstTotal || stage == "patching_sinf" || now.timeIntervalSince(self.lastQueuePersistTime) >= 4.0 {
                        self.lastQueuePersistTime = now
                        self.persistDownloadsQueue()
                    }
                }
            }
        }

        Task {
            do {
                JITHelper.prepareStartupJITPoolIfNeeded()
                try await ensureRuntimePrepared()
                guard activeAttemptIDs[downloadId] == attemptId,
                      let currentItem = activeDownloads.first(where: { $0.id == downloadId }),
                      currentItem.isRunning else {
                    return
                }
                _ = try await runBridge { errPtr in
                    client.download(
                        attemptId,
                        accountID: account.id,
                        appID: item.app.id,
                        bundleID: item.bundleId,
                        appName: item.appName,
                        price: item.app.price,
                        externalVersionID: item.externalVersionId,
                        platformName: item.platform,
                        outputDir: outputDir,
                        purchaseIfNeeded: true,
                        listener: listener,
                        error: errPtr
                    )
                }
                guard activeAttemptIDs[downloadId] == attemptId else { return }
                activeAttemptIDs.removeValue(forKey: downloadId)
                if let idx = activeDownloads.firstIndex(where: { $0.id == downloadId }) {
                    activeDownloads[idx].percent = 1.0
                    activeDownloads[idx].speedBytesPerSec = 0
                    activeDownloads[idx].stage = "completed"
                    activeDownloads[idx].state = .completed
                    activeDownloads[idx].errorMessage = nil
                }
                persistDownloadsQueue()
                scheduleNextQueuedDownloads()
                BackgroundDownloadManager.shared.updateActiveDownloadState(isActive: hasActiveDownloads)
                BackgroundDownloadManager.shared.notifyDownloadCompleted(
                    appName: item.appName,
                    versionLabel: item.versionLabel,
                    accountEmail: account.email
                )
                refreshDownloadedFiles()
            } catch {
                let errText = error.localizedDescription
                let currentAttempt = activeAttemptIDs[downloadId]
                let isSameAttempt = (currentAttempt == attemptId)
                let isPausedCurrent = (currentAttempt == nil && activeDownloads.first(where: { $0.id == downloadId })?.isPaused == true)

                if errText.contains("download_paused") && (isSameAttempt || isPausedCurrent) {
                    activeAttemptIDs.removeValue(forKey: downloadId)
                    if activeDownloads.contains(where: { $0.id == downloadId }) {
                        let persisted = (try? await runBlocking {
                            client.getPartialDownloadBytes(outputDir, bundleID: item.bundleId, appID: item.app.id)
                        }) ?? 0
                        if let currentIdx = activeDownloads.firstIndex(where: { $0.id == downloadId }),
                           activeDownloads[currentIdx].isPaused || isSameAttempt {
                            var pausedUpdated = activeDownloads[currentIdx]
                            pausedUpdated.state = .paused
                            pausedUpdated.stage = "paused"
                            pausedUpdated.speedBytesPerSec = 0
                            pausedUpdated.errorMessage = nil
                            if persisted > 0 {
                                pausedUpdated.downloadedBytes = max(pausedUpdated.downloadedBytes, persisted)
                                let total = pausedUpdated.totalBytes
                                if total > 0 {
                                    pausedUpdated.percent = min(1.0, Double(pausedUpdated.downloadedBytes) / Double(total))
                                }
                            }
                            activeDownloads[currentIdx] = pausedUpdated
                        }
                    }
                    persistDownloadsQueue()
                    scheduleNextQueuedDownloads()
                    BackgroundDownloadManager.shared.updateActiveDownloadState(isActive: hasActiveDownloads)
                    return
                }

                guard isSameAttempt else { return }
                activeAttemptIDs.removeValue(forKey: downloadId)
                if errText.contains("download_canceled") {
                    persistDownloadsQueue()
                    scheduleNextQueuedDownloads()
                    BackgroundDownloadManager.shared.updateActiveDownloadState(isActive: hasActiveDownloads)
                    return
                }

                DebugLogger.log("download() error (\(item.bundleId)): \(errText)")
                if let idx = activeDownloads.firstIndex(where: { $0.id == downloadId }) {
                    activeDownloads[idx].speedBytesPerSec = 0
                    activeDownloads[idx].stage = "failed"
                    activeDownloads[idx].state = .failed
                    activeDownloads[idx].errorMessage = errText
                }
                persistDownloadsQueue()
                scheduleNextQueuedDownloads()
                BackgroundDownloadManager.shared.updateActiveDownloadState(isActive: hasActiveDownloads)
                BackgroundDownloadManager.shared.notifyDownloadFailed(
                    appName: item.appName,
                    error: errText
                )
            }
        }
    }

    func cancelDownload(id: String) {
        let removedItem = activeDownloads.first(where: { $0.id == id })
        let attemptId = activeAttemptIDs.removeValue(forKey: id)
        if let attemptId {
            client?.cancelDownload(attemptId)
        }
        activeDownloads.removeAll { $0.id == id }
        persistDownloadsQueue()
        scheduleNextQueuedDownloads()
        BackgroundDownloadManager.shared.updateActiveDownloadState(isActive: hasActiveDownloads)

        if let item = removedItem, let client {
            let outputDir = accountDownloadDirectory(for: item.accountEmail).path
            workQueue.async {
                client.cleanupPartialDownload(outputDir, bundleID: item.bundleId, appID: item.app.id)
            }
        }
    }

    func removeFinishedDownloadEntry(id: String) {
        activeDownloads.removeAll { $0.id == id }
        persistDownloadsQueue()
    }

    func clearCompletedDownloads() {
        activeDownloads.removeAll { $0.isCompleted || $0.isFailed }
        persistDownloadsQueue()
    }

    private func persistDownloadsQueue() {
        guard let url = downloadsQueueFileURL else { return }
        let pending = activeDownloads.filter { !$0.isCompleted }
        if pending.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        if let data = try? encoder.encode(pending) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func restoreDownloadsQueue() {
        guard let url = downloadsQueueFileURL,
              let data = try? Data(contentsOf: url),
              var saved = try? decoder.decode([ActiveDownload].self, from: data) else {
            return
        }
        for idx in saved.indices {
            if saved[idx].isRunning {
                saved[idx].state = .paused
                saved[idx].stage = "paused"
                saved[idx].speedBytesPerSec = 0
            }
            if saved[idx].totalBytes <= 0 {
                saved[idx].totalBytes = max(0, saved[idx].app.fileSizeBytes ?? 0)
            }
            if saved[idx].isPaused, let client {
                let outputDir = accountDownloadDirectory(for: saved[idx].accountEmail).path
                let bytes = client.getPartialDownloadBytes(outputDir, bundleID: saved[idx].bundleId, appID: saved[idx].app.id)
                if bytes > 0 {
                    saved[idx].downloadedBytes = max(saved[idx].downloadedBytes, bytes)
                    if saved[idx].totalBytes > 0 {
                        saved[idx].percent = min(1.0, Double(saved[idx].downloadedBytes) / Double(saved[idx].totalBytes))
                    }
                }
            }
        }
        self.activeDownloads = saved
    }

    func refreshDownloadedFiles() {
        let fm = FileManager.default
        let rootDir = downloadsDirectory
        guard let topEntries = try? fm.contentsOfDirectory(
            at: rootDir,
            includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            downloadedFiles = []
            return
        }

        var collected: [DownloadedIPA] = []

        for entry in topEntries {
            let resourceValues = try? entry.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .creationDateKey])
            if resourceValues?.isDirectory == true {
                let accountLabel = entry.lastPathComponent
                let subURLs = (try? fm.contentsOfDirectory(
                    at: entry,
                    includingPropertiesForKeys: [.fileSizeKey, .creationDateKey],
                    options: [.skipsHiddenFiles]
                )) ?? []
                for fileURL in subURLs where fileURL.pathExtension.lowercased() == "ipa" {
                    let fileVals = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
                    collected.append(
                        DownloadedIPA(
                            id: fileURL,
                            url: fileURL,
                            name: fileURL.lastPathComponent,
                            accountEmail: accountLabel,
                            size: Int64(fileVals?.fileSize ?? 0),
                            createdAt: fileVals?.creationDate ?? Date()
                        )
                    )
                }
            } else if entry.pathExtension.lowercased() == "ipa" {
                collected.append(
                    DownloadedIPA(
                        id: entry,
                        url: entry,
                        name: entry.lastPathComponent,
                        accountEmail: Self.uncategorizedAccountLabel,
                        size: Int64(resourceValues?.fileSize ?? 0),
                        createdAt: resourceValues?.creationDate ?? Date()
                    )
                )
            }
        }

        downloadedFiles = collected.sorted { $0.createdAt > $1.createdAt }
    }

    func renameDownloadedFile(_ file: DownloadedIPA, newName: String) throws {
        var cleaned = Self.sanitizeFolderName(newName)
        if !cleaned.lowercased().hasSuffix(".ipa") {
            cleaned += ".ipa"
        }
        let destination = file.url.deletingLastPathComponent().appendingPathComponent(cleaned)
        guard destination != file.url else { return }
        try FileManager.default.moveItem(at: file.url, to: destination)
        refreshDownloadedFiles()
    }

    func importIPAFiles(from urls: [URL], autoInstallSingle: Bool = true) {
        let fm = FileManager.default
        let rootPath = downloadsDirectory.resolvingSymlinksInPath().standardizedFileURL.path
        let targetDir = accountDownloadDirectory(for: Self.importedAccountLabel)
        var importedURLs: [URL] = []
        var skippedNonIPA = 0

        for url in urls {
            let hasScope = url.startAccessingSecurityScopedResource()
            defer {
                if hasScope {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            guard url.pathExtension.lowercased() == "ipa" else {
                skippedNonIPA += 1
                continue
            }

            let sourceStandardized = url.resolvingSymlinksInPath().standardizedFileURL
            if sourceStandardized.path.hasPrefix(rootPath + "/") {
                importedURLs.append(sourceStandardized)
                continue
            }

            let rawBaseName = sourceStandardized.deletingPathExtension().lastPathComponent
            let safeBaseName = Self.sanitizeFolderName(rawBaseName)
            var destination = targetDir.appendingPathComponent("\(safeBaseName).ipa")
            var suffix = 2
            while fm.fileExists(atPath: destination.path) {
                destination = targetDir.appendingPathComponent("\(safeBaseName) (\(suffix)).ipa")
                suffix += 1
            }

            do {
                try fm.copyItem(at: url, to: destination)
                importedURLs.append(destination.standardizedFileURL)
            } catch {
                DebugLogger.log("importIPAFiles copy error (\(url.lastPathComponent)): \(error.localizedDescription)")
            }
        }

        refreshDownloadedFiles()

        let matched = downloadedFiles.filter { file in
            let stdPath = file.url.resolvingSymlinksInPath().standardizedFileURL.path
            return importedURLs.contains { $0.path == stdPath }
        }

        if matched.isEmpty {
            if skippedNonIPA > 0 {
                showToast(
                    kind: .info,
                    icon: "exclamationmark.triangle.fill",
                    title: "Vui lòng chọn file có đuôi .ipa"
                )
            }
            return
        }

        if matched.count == 1, let single = matched.first {
            showToast(
                kind: .info,
                icon: "checkmark.circle.fill",
                title: "Đã nhập \(single.name)",
                subtitle: "Lưu vào \(single.accountEmail)"
            )
            if autoInstallSingle {
                pendingFileToInstall = single
            }
        } else {
            showToast(
                kind: .info,
                icon: "checkmark.circle.fill",
                title: "Đã nhập \(matched.count) file .ipa",
                subtitle: "Lưu vào \(Self.importedAccountLabel)"
            )
        }
    }

    func openInFilesApp() {
        let encodedPath = downloadsDirectory.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? downloadsDirectory.path
        if let folderURL = URL(string: "shareddocuments://\(encodedPath)"),
           UIApplication.shared.canOpenURL(folderURL) {
            UIApplication.shared.open(folderURL)
            return
        }
        if let rootURL = URL(string: "shareddocuments://") {
            UIApplication.shared.open(rootURL)
        }
    }

    // MARK: - Global Toast

    @discardableResult
    func showToast(
        kind: AppToastKind,
        icon: String,
        title: String,
        subtitle: String? = nil,
        actionTitle: String? = nil,
        durationNanoseconds: UInt64 = 3_500_000_000,
        autoDismiss: Bool = true
    ) -> UUID {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        let banner = AppToastBanner(
            id: UUID(),
            kind: kind,
            icon: icon,
            title: title,
            subtitle: subtitle,
            actionTitle: actionTitle
        )
        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
            activeToast = banner
        }
        let bannerID = banner.id
        if autoDismiss {
            toastDismissTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: durationNanoseconds)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.activeToast?.id == bannerID else { return }
                    self.dismissToast()
                }
            }
        }
        return bannerID
    }

    func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        guard activeToast != nil else { return }
        withAnimation(.easeInOut(duration: 0.26)) {
            activeToast = nil
        }
    }

    func deleteDownloadedFile(_ file: DownloadedIPA) {
        deleteDownloadedFilesWithUndo([file])
    }

    func deleteDownloadedFilesWithUndo(_ files: [DownloadedIPA]) {
        guard !files.isEmpty else { return }
        commitPendingDeletion(dismissToast: false)

        let fm = FileManager.default
        let batchID = UUID()
        let trashDir = fm.temporaryDirectory
            .appendingPathComponent("undo_trash", isDirectory: true)
            .appendingPathComponent(batchID.uuidString, isDirectory: true)
        try? fm.createDirectory(at: trashDir, withIntermediateDirectories: true)

        var movedEntries: [(originalURL: URL, trashURL: URL)] = []
        var totalBytes: Int64 = 0

        for (idx, file) in files.enumerated() {
            let trashURL = trashDir.appendingPathComponent("\(idx)_\(file.url.lastPathComponent)")
            do {
                try fm.moveItem(at: file.url, to: trashURL)
                movedEntries.append((originalURL: file.url, trashURL: trashURL))
                totalBytes += file.size
                let parentDir = file.url.deletingLastPathComponent()
                if parentDir != downloadsDirectory,
                   let remaining = try? fm.contentsOfDirectory(atPath: parentDir.path),
                   remaining.isEmpty {
                    try? fm.removeItem(at: parentDir)
                }
            } catch {
                DebugLogger.log("deleteDownloadedFilesWithUndo move error: \(error.localizedDescription)")
            }
        }

        guard !movedEntries.isEmpty else {
            try? fm.removeItem(at: trashDir)
            return
        }

        let banner = UndoDeleteBanner(id: batchID, count: movedEntries.count, totalBytes: totalBytes)
        pendingUndoBatch = PendingDeleteBatch(id: batchID, trashDir: trashDir, entries: movedEntries)
        undoDeleteBanner = banner
        refreshDownloadedFiles()

        let toastID = showToast(
            kind: .deleteUndo(count: movedEntries.count, formattedSize: banner.formattedSize),
            icon: "trash.fill",
            title: "Đã xóa \(movedEntries.count) file .ipa",
            subtitle: banner.formattedSize,
            actionTitle: "Hoàn tác",
            durationNanoseconds: 5_000_000_000,
            autoDismiss: false
        )
        pendingUndoToastID = toastID

        undoCommitTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.commitPendingDeletion(dismissToast: true)
            }
        }
    }

    func undoLastDeletion() {
        undoCommitTask?.cancel()
        undoCommitTask = nil
        let targetToastID = pendingUndoToastID
        pendingUndoToastID = nil

        guard let batch = pendingUndoBatch else {
            undoDeleteBanner = nil
            if let targetToastID, activeToast?.id == targetToastID {
                dismissToast()
            } else if case .deleteUndo = activeToast?.kind {
                dismissToast()
            }
            return
        }
        let fm = FileManager.default
        for entry in batch.entries {
            let parentDir = entry.originalURL.deletingLastPathComponent()
            try? fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
            if !fm.fileExists(atPath: entry.originalURL.path) {
                try? fm.moveItem(at: entry.trashURL, to: entry.originalURL)
            }
        }
        try? fm.removeItem(at: batch.trashDir)
        pendingUndoBatch = nil
        undoDeleteBanner = nil
        refreshDownloadedFiles()

        if let targetToastID, activeToast?.id == targetToastID {
            dismissToast()
        } else if case .deleteUndo = activeToast?.kind {
            dismissToast()
        }
    }

    func commitPendingDeletion(dismissToast shouldDismissToast: Bool = true) {
        undoCommitTask?.cancel()
        undoCommitTask = nil
        if let batch = pendingUndoBatch {
            try? FileManager.default.removeItem(at: batch.trashDir)
        }
        pendingUndoBatch = nil
        let targetToastID = pendingUndoToastID
        if shouldDismissToast {
            pendingUndoToastID = nil
        }
        undoDeleteBanner = nil
        if shouldDismissToast,
           let targetToastID,
           activeToast?.id == targetToastID {
            dismissToast()
        }
    }

    func deleteDownloadedFiles(forAccount accountEmail: String?) {
        let targets = downloadedFiles.filter { accountEmail == nil || $0.accountEmail == accountEmail }
        deleteDownloadedFilesWithUndo(targets)
    }

    // MARK: - IPA Package Metadata & Owned Apps

    func loadIPAMetadataIfNeeded(for file: DownloadedIPA) async {
        if let cached = ipaMetaCache[file.url], cached.fileSize == file.size {
            return
        }
        guard !loadingIPAMetaURLs.contains(file.url), let client else { return }
        loadingIPAMetaURLs.insert(file.url)
        defer { loadingIPAMetaURLs.remove(file.url) }

        do {
            let json = try await runIPAMetaBridge { errPtr in
                client.inspectIPA(file.url.path, error: errPtr)
            }
            let session = try decoder.decode(InstallSession.self, from: Data(json.utf8))
            ipaMetaCache[file.url] = IPAPackageMeta(
                bundleId: session.bundleId,
                version: session.version,
                minimumOsVersion: session.minimumOsVersion,
                fileSize: session.fileSize
            )
        } catch {
            // Ignore unreadable IPA metadata on background scan
        }
    }

    func inspectIPADetail(for file: DownloadedIPA) async throws -> IPADetailInfo {
        guard let client else {
            throw NSError(domain: "IPADownloader", code: -1, userInfo: [NSLocalizedDescriptionKey: "Core not initialized"])
        }
        let json = try await runIPAMetaBridge { errPtr in
            client.inspectIPADetail(file.url.path, error: errPtr)
        }
        return try decoder.decode(IPADetailInfo.self, from: Data(json.utf8))
    }

    private func ownedAppsCacheURL(for accountId: String) -> URL? {
        baseDirURL?.appendingPathComponent("owned_apps_\(accountId).json")
    }

    func loadOwnedApps(for account: AppleAccount, refresh: Bool = false) async {
        if ownedAppsByAccount[account.id] == nil,
           let url = ownedAppsCacheURL(for: account.id),
           let data = try? Data(contentsOf: url),
           let cached = try? decoder.decode(CachedOwnedApps.self, from: data) {
            ownedAppsByAccount[account.id] = cached
        }

        if !refresh, let existing = ownedAppsByAccount[account.id], !existing.apps.isEmpty {
            return
        }

        guard let client else {
            ownedAppsError = "Core not initialized"
            return
        }

        isLoadingOwnedApps = true
        ownedAppsError = nil
        defer { isLoadingOwnedApps = false }

        do {
            JITHelper.prepareStartupJITPoolIfNeeded()
            try await ensureRuntimePrepared()
            let json = try await runBridge { errPtr in
                client.listOwnedApps(account.id, page: 1, limit: 100, platformName: "", error: errPtr)
            }
            let page = try decoder.decode(OwnedAppsPage.self, from: Data(json.utf8))
            let cached = CachedOwnedApps(
                updatedAt: Date(),
                totalCount: page.totalCount,
                hasMore: page.hasMore,
                loadedPage: page.page,
                apps: page.results
            )
            ownedAppsByAccount[account.id] = cached
            if let url = ownedAppsCacheURL(for: account.id),
               let encoded = try? encoder.encode(cached) {
                try? encoded.write(to: url, options: .atomic)
            }
        } catch {
            ownedAppsError = error.localizedDescription
            DebugLogger.log("loadOwnedApps() error: \(error.localizedDescription)")
        }
    }

    func loadMoreOwnedApps(for account: AppleAccount) async {
        guard let client,
              !isLoadingMoreOwnedApps,
              let current = ownedAppsByAccount[account.id],
              current.hasMore else {
            return
        }

        isLoadingMoreOwnedApps = true
        ownedAppsError = nil
        defer { isLoadingMoreOwnedApps = false }

        do {
            try await ensureRuntimePrepared()
            let nextPage = current.loadedPage + 1
            let json = try await runBridge { errPtr in
                client.listOwnedApps(account.id, page: nextPage, limit: 100, platformName: "", error: errPtr)
            }
            let page = try decoder.decode(OwnedAppsPage.self, from: Data(json.utf8))
            var merged = current.apps
            var seen = Set(merged.map(\.id))
            for app in page.results where seen.insert(app.id).inserted {
                merged.append(app)
            }
            let updated = CachedOwnedApps(
                updatedAt: Date(),
                totalCount: page.totalCount,
                hasMore: page.hasMore,
                loadedPage: page.page,
                apps: merged
            )
            ownedAppsByAccount[account.id] = updated
            if let url = ownedAppsCacheURL(for: account.id),
               let encoded = try? encoder.encode(updated) {
                try? encoded.write(to: url, options: .atomic)
            }
        } catch {
            ownedAppsError = error.localizedDescription
            DebugLogger.log("loadMoreOwnedApps() error: \(error.localizedDescription)")
        }
    }

    // MARK: - Direct On-Device OTA Installer (itms-services://)

    func startIPAInstaller(for file: DownloadedIPA) async throws -> InstallSession {
        guard let client else {
            throw NSError(domain: "IPADownloader", code: -1, userInfo: [NSLocalizedDescriptionKey: "Core not initialized"])
        }

        installStage = "ready"
        installTLSDiagnostic = nil
        installSentBytes = 0
        installTotalBytes = file.size
        installPercent = 0

        let installLock = NSLock()
        var lastInstallUIUpdate = Date.distantPast
        var lastReportedInstallStage = ""

        let listener = BridgeInstallProgressListener { [weak self] stage, sent, total, pct in
            let isDiagnostic = stage.hasPrefix("tls_log:") || stage.hasPrefix("tls_error:")
            if !isDiagnostic {
                let now = Date()
                installLock.lock()
                let stageChanged = (stage != lastReportedInstallStage)
                let shouldEmit = stageChanged || pct >= 1.0 || now.timeIntervalSince(lastInstallUIUpdate) >= 0.12
                if shouldEmit {
                    lastInstallUIUpdate = now
                    lastReportedInstallStage = stage
                }
                installLock.unlock()
                guard shouldEmit else { return }
            }

            Task { @MainActor in
                guard let self else { return }
                if stage.hasPrefix("tls_log:") {
                    let msg = String(stage.dropFirst("tls_log:".count))
                    DebugLogger.log("OTA HTTPS server: \(msg)")
                    return
                }
                if stage.hasPrefix("tls_error:") {
                    let msg = String(stage.dropFirst("tls_error:".count))
                    DebugLogger.log("OTA HTTPS server TLS log: \(msg)")
                    self.installTLSDiagnostic = msg
                    return
                }
                if stage != self.installStage {
                    DebugLogger.log("OTA install stage -> \(stage)")
                    self.installStage = stage
                }
                if self.installSentBytes != sent {
                    self.installSentBytes = sent
                }
                if self.installTotalBytes != total {
                    self.installTotalBytes = total
                }
                if abs(self.installPercent - pct) >= 0.002 || pct >= 1.0 || pct == 0 {
                    self.installPercent = pct
                }
            }
        }

        let json = try await runBridge { errPtr in
            client.startIPAInstaller(file.url.path, listener: listener, error: errPtr)
        }
        let session = try decoder.decode(InstallSession.self, from: Data(json.utf8))
        activeInstallSession = session
        BackgroundDownloadManager.shared.updateActiveDownloadState(isActive: hasActiveDownloads)
        DebugLogger.log("OTA installer started: host=\(session.httpsHost ?? "localhost") http=\(session.httpPort) https=\(session.httpsPort)")
        return session
    }

    func stopIPAInstaller() {
        client?.stopIPAInstaller()
        activeInstallSession = nil
        isCACertServerRunning = false
        installStage = "ready"
        installTLSDiagnostic = nil
        installPercent = 0
        BackgroundDownloadManager.shared.updateActiveDownloadState(isActive: hasActiveDownloads)
    }

    func verifyLocalHTTPSLoopback(host: String, httpsPort: Int) async -> String? {
        guard let url = URL(string: "https://\(host):\(httpsPort)/ping") else {
            return "URL \(host) không hợp lệ"
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 4
        let config = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let body = String(data: data, encoding: .utf8) ?? ""
            DebugLogger.log("OTA HTTPS self-test OK (\(host):\(httpsPort)): status=\(code) body=\(body)")
            return nil
        } catch {
            let nsErr = error as NSError
            let msg = "Self-test https://\(host):\(httpsPort) lỗi (\(nsErr.domain) \(nsErr.code)): \(nsErr.localizedDescription)"
            DebugLogger.log("OTA HTTPS self-test FAILED: \(msg)")
            return msg
        }
    }

    func startCACertServer() async throws -> URL {
        guard let client else {
            throw NSError(domain: "IPADownloader", code: -1, userInfo: [NSLocalizedDescriptionKey: "Core not initialized"])
        }
        isCACertServerRunning = true
        BackgroundDownloadManager.shared.updateActiveDownloadState(isActive: hasActiveDownloads)

        let jsonStr = try await runBridge { errPtr in
            client.startCACertServer(errPtr)
        }
        let dto = try decoder.decode(InstallSession.self, from: Data(jsonStr.utf8))
        guard let url = URL(string: dto.caCertUrl) else {
            isCACertServerRunning = false
            BackgroundDownloadManager.shared.updateActiveDownloadState(isActive: hasActiveDownloads)
            throw NSError(domain: "IPADownloader", code: -3, userInfo: [NSLocalizedDescriptionKey: "Invalid CA certificate URL"])
        }
        await refreshLocalCATrustState()
        return url
    }

    func refreshLocalCATrustState() async {
        guard let client else { return }
        do {
            let jsonStr = try await runBridge { errPtr in
                client.getInstallerCertChainJSON(errPtr)
            }
            let payload = try decoder.decode(InstallerCertChainPayload.self, from: Data(jsonStr.utf8))
            let isSystemTrusted = Self.evaluateLocalTLSLeafTrust(leafDER: payload.leafDer)
            if isSystemTrusted {
                self.localCATrustState = .trusted
                if self.isCACertServerRunning && self.activeInstallSession == nil {
                    self.isCACertServerRunning = false
                    BackgroundDownloadManager.shared.updateActiveDownloadState(isActive: self.hasActiveDownloads)
                }
            } else {
                self.localCATrustState = .notInstalled
            }
        } catch {
            self.localCATrustState = .notInstalled
        }
    }

    private nonisolated static func evaluateLocalTLSLeafTrust(leafDER: Data) -> Bool {
        guard let leafCert = SecCertificateCreateWithData(nil, leafDER as CFData) else {
            return false
        }
        let policy = SecPolicyCreateSSL(true, "localhost" as CFString)
        var trust: SecTrust?
        // Pass ONLY the leaf certificate so trustd must verify against the Root CA installed & trusted in iOS Settings.
        let status = SecTrustCreateWithCertificates([leafCert] as CFArray, policy, &trust)
        guard status == errSecSuccess, let trust else {
            return false
        }
        var cfError: CFError?
        return SecTrustEvaluateWithError(trust, &cfError)
    }

    // MARK: - Helpers

    private func runBridge(_ work: @escaping (NSErrorPointer) -> String) async throws -> String {
        try await runBlocking(on: workQueue) {
            var err: NSError?
            let result = work(&err)
            if let err {
                throw err
            }
            return result
        }
    }

    private func runIPAMetaBridge(_ work: @escaping (NSErrorPointer) -> String) async throws -> String {
        try await runBlocking(on: ipaMetaQueue) {
            var err: NSError?
            let result = work(&err)
            if let err {
                throw err
            }
            return result
        }
    }

    private func runBlocking<T>(on queue: DispatchQueue? = nil, _ work: @escaping () throws -> T) async throws -> T {
        let targetQueue = queue ?? workQueue
        return try await withCheckedThrowingContinuation { continuation in
            targetQueue.async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}

private struct PendingDeleteBatch {
    let id: UUID
    let trashDir: URL
    let entries: [(originalURL: URL, trashURL: URL)]
}

private final class BridgeProgressListener: NSObject, IpatoolbridgeProgressListenerProtocol {
    private let handler: (String, Int64, Int64, Double, String) -> Void

    init(handler: @escaping (String, Int64, Int64, Double, String) -> Void) {
        self.handler = handler
    }

    func onProgress(_ downloadID: String?, downloadedBytes: Int64, totalBytes: Int64, percent: Double, stage: String?) {
        handler(downloadID ?? "", downloadedBytes, totalBytes, percent, stage ?? "")
    }
}

private final class BridgeInstallProgressListener: NSObject, IpatoolbridgeInstallProgressListenerProtocol {
    private let handler: (String, Int64, Int64, Double) -> Void

    init(handler: @escaping (String, Int64, Int64, Double) -> Void) {
        self.handler = handler
    }

    func onInstallProgress(_ stage: String?, sentBytes: Int64, totalBytes: Int64, percent: Double) {
        handler(stage ?? "ready", sentBytes, totalBytes, percent)
    }
}

private struct AccountRawFilesPayload: Decodable {
    let keychainB64: String
    let cookiesB64: String?
}

private struct PublicVersionHistoryResponse: Decodable {
    let data: [PublicVersionHistoryItem]?
}

private struct PublicVersionHistoryItem: Decodable {
    let bundleVersion: String
    let versionIdString: String
    let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case bundleVersion = "bundle_version"
        case externalIdentifier = "external_identifier"
        case createdAt = "created_at"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.bundleVersion = (try? container.decode(String.self, forKey: .bundleVersion)) ?? ""
        if let intId = try? container.decode(Int64.self, forKey: .externalIdentifier) {
            self.versionIdString = String(intId)
        } else if let strId = try? container.decode(String.self, forKey: .externalIdentifier) {
            self.versionIdString = strId
        } else {
            self.versionIdString = ""
        }
        self.createdAt = try? container.decode(String.self, forKey: .createdAt)
    }
}

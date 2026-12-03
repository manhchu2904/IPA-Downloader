import Foundation

struct AppleAccount: Codable, Identifiable, Hashable {
    let id: String
    let email: String
    let name: String
    let storeFront: String
    let directoryServicesId: String
    let pod: String

    var displayName: String {
        name.isEmpty ? email : name
    }

    var storefrontCountryCode: String {
        let prefix = storeFront.split(separator: "-").first.map(String.init) ?? storeFront
        return Storefront.all.first(where: { $0.id == prefix })?.code ?? prefix
    }
}

struct LoginResponse: Codable {
    let success: Bool
    let authCodeRequired: Bool
    let account: AppleAccount?
    let error: String?
}

struct AppItem: Codable, Identifiable, Hashable {
    let id: Int64
    let bundleId: String
    let name: String
    let version: String
    let price: Double
    let artworkUrl: String?
    let sellerName: String?
    let platforms: [String]?
    let fileSizeBytes: Int64?
    let minimumOsVersion: String?
    let purchaseDate: String?
    let isDelisted: Bool?

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoFallbackFormatter = ISO8601DateFormatter()

    private static let purchaseDateDisplayCache: NSCache<NSString, NSString> = {
        let cache = NSCache<NSString, NSString>()
        cache.countLimit = 1000
        return cache
    }()

    var formattedPrice: String {
        price <= 0 ? "Free" : String(format: "$%.2f", price)
    }

    var formattedFileSize: String? {
        guard let bytes = fileSizeBytes, bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var minimumOSLabel: String? {
        guard let minOS = minimumOsVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
              !minOS.isEmpty else {
            return nil
        }
        return "iOS \(minOS)+"
    }

    var isRemovedFromStore: Bool {
        isDelisted == true
    }

    var parsedPurchaseDate: Date? {
        guard let purchaseDate, !purchaseDate.isEmpty else { return nil }
        return Self.isoFormatter.date(from: purchaseDate)
            ?? Self.isoFallbackFormatter.date(from: purchaseDate)
    }

    var formattedPurchaseDate: String? {
        guard let purchaseDate, !purchaseDate.isEmpty else { return nil }
        let key = purchaseDate as NSString
        if let cached = Self.purchaseDateDisplayCache.object(forKey: key) {
            return cached as String
        }
        guard let parsed = parsedPurchaseDate else { return nil }
        let formatted = parsed.formatted(date: .numeric, time: .omitted)
        Self.purchaseDateDisplayCache.setObject(formatted as NSString, forKey: key)
        return formatted
    }
}

struct VersionHistory: Codable {
    let latestVersionId: String
    let versionIds: [String]
}

struct VersionMetadata: Codable, Identifiable {
    var id: String { versionId }
    let versionId: String
    let displayVersion: String
    let releaseDate: String?
}

struct DownloadResult: Codable {
    let filePath: String
    let fileName: String
    let fileSize: Int64
}

enum DownloadState: String, Codable {
    case preparing
    case downloading
    case paused
    case patching
    case completed
    case failed
}

struct ActiveDownload: Identifiable, Codable {
    let id: String
    let app: AppItem
    let externalVersionId: String
    let versionLabel: String
    let platform: String
    let accountId: String
    let accountEmail: String
    var downloadedBytes: Int64 = 0
    var totalBytes: Int64 = 0
    var speedBytesPerSec: Double = 0
    var percent: Double = 0
    var stage: String = "preparing"
    var state: DownloadState = .preparing
    var errorMessage: String?

    var appName: String { app.name }
    var bundleId: String { app.bundleId }
    var isCompleted: Bool { state == .completed }
    var isPaused: Bool { state == .paused }
    var isFailed: Bool { state == .failed }
    var isRunning: Bool {
        state == .preparing || state == .downloading || state == .patching
    }
}

struct DownloadedIPA: Identifiable, Hashable {
    let id: URL
    let url: URL
    let name: String
    let accountEmail: String
    let size: Int64
    let createdAt: Date

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

struct InstallSession: Codable, Identifiable {
    var id: String { "\(bundleId)_\(httpPort)" }
    let bundleId: String
    let appName: String
    let version: String
    let minimumOsVersion: String?
    let fileSize: Int64
    let httpPort: Int
    let httpsPort: Int
    let httpsHost: String?
    let directItmsUrl: String
    let localHttpsItmsUrl: String
    let localHttpsFallbackItmsUrl: String?
    let safariInstallUrl: String
    let caCertUrl: String

    var minimumOSLabel: String? {
        guard let minOS = minimumOsVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
              !minOS.isEmpty else {
            return nil
        }
        return "iOS \(minOS)+"
    }
}

struct IPAPackageMeta: Codable, Hashable {
    let bundleId: String
    let version: String
    let minimumOsVersion: String?
    let fileSize: Int64

    var minimumOSLabel: String? {
        guard let minOS = minimumOsVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
              !minOS.isEmpty else {
            return nil
        }
        return "iOS \(minOS)+"
    }
}

struct OwnedAppsPage: Codable {
    let count: Int
    let totalCount: Int
    let page: Int
    let hasMore: Bool
    let results: [AppItem]
}

struct CachedOwnedApps: Codable {
    let updatedAt: Date
    let totalCount: Int
    let hasMore: Bool
    let loadedPage: Int
    let apps: [AppItem]
}

struct UndoDeleteBanner: Identifiable, Equatable {
    let id: UUID
    let count: Int
    let totalBytes: Int64

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
    }
}

enum AppToastKind: Equatable {
    case download(accountEmail: String)
    case deleteUndo(count: Int, formattedSize: String)
    case info
}

struct AppToastBanner: Identifiable, Equatable {
    let id: UUID
    let kind: AppToastKind
    let icon: String
    let title: String
    let subtitle: String?
    let actionTitle: String?
}

enum LocalCACertTrustState: Equatable {
    case notInstalled
    case profileDownloadedNotTrusted
    case trusted

    var title: String {
        switch self {
        case .notInstalled:
            return "Chưa cài đặt / Chưa tin cậy"
        case .profileDownloadedNotTrusted:
            return "Đã tải hồ sơ • Chưa bật Tin cậy"
        case .trusted:
            return "Đã cài đặt & Đã tin cậy"
        }
    }

    var iconName: String {
        switch self {
        case .notInstalled:
            return "xmark.shield.fill"
        case .profileDownloadedNotTrusted:
            return "exclamationmark.shield.fill"
        case .trusted:
            return "checkmark.shield.fill"
        }
    }
}

struct InstallerCertChainPayload: Codable {
    let caDer: Data
    let leafDer: Data
}

struct AccountBackupEntry: Codable {
    let id: String
    let email: String
    let keychainData: Data
    let cookiesData: Data?
    let ownedAppsCacheData: Data?
}

struct AccountBackupPayload: Codable {
    let version: Int
    let createdAt: Date
    let deviceMac: String?
    let accounts: [AccountBackupEntry]
}

struct IPADetailInfo: Codable, Hashable {
    let appName: String
    let bundleId: String
    let version: String
    let buildVersion: String?
    let minimumOsVersion: String?
    let executableName: String?
    let supportedDevices: [String]
    let fileSize: Int64
    let uncompressedSize: Int64
    let entryCount: Int
    let frameworkCount: Int
    let extensionCount: Int
    let hasSinf: Bool
    let hasMobileProvision: Bool
    let appleId: String?
    let itemId: Int64?
    let externalVersionId: Int64?
    let artistName: String?
    let purchaseDate: String?
    let releaseDate: String?

    private static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoFallbackFormatter = ISO8601DateFormatter()

    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    var formattedUncompressedSize: String {
        ByteCountFormatter.string(fromByteCount: uncompressedSize, countStyle: .file)
    }

    var minimumOSLabel: String? {
        guard let minOS = minimumOsVersion?.trimmingCharacters(in: .whitespacesAndNewlines),
              !minOS.isEmpty else {
            return nil
        }
        return "iOS \(minOS)+"
    }

    var devicesLabel: String? {
        guard !supportedDevices.isEmpty else { return nil }
        return supportedDevices.joined(separator: " • ")
    }

    var formattedPurchaseDate: String? {
        Self.formatISODate(purchaseDate)
    }

    var formattedReleaseDate: String? {
        Self.formatISODate(releaseDate)
    }

    private static func formatISODate(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let date = Self.isoFormatter.date(from: raw) ?? Self.isoFallbackFormatter.date(from: raw) {
            return date.formatted(date: .abbreviated, time: .shortened)
        }
        return raw
    }
}

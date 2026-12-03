import Foundation
import Security

enum VaultKeyStorageMode: Equatable {
    case iosKeychain
    case localProtectedFile

    var iconName: String {
        switch self {
        case .iosKeychain:
            return "lock.shield.fill"
        case .localProtectedFile:
            return "checkmark.shield.fill"
        }
    }

    var detailText: String {
        switch self {
        case .iosKeychain:
            return "Dữ liệu tài khoản được mã hóa AES-256-GCM bằng khóa cục bộ trong iOS Keychain (không đồng bộ iCloud)."
        case .localProtectedFile:
            return "Dữ liệu tài khoản được mã hóa AES-256-GCM bằng khóa cục bộ có iOS File Protection (không đồng bộ iCloud)."
        }
    }
}

struct VaultKeyResolution {
    let hexKey: String
    let mode: VaultKeyStorageMode
}

enum AccountVaultKeyManager {
    private static let serviceName = "com.ipadl.app.account-vault"
    private static let accountName = "master-key-v1"
    private static let keyLength = 32
    private static let fallbackFileName = ".vault.key"

    static func protectCoreDirectories(baseDir: URL) {
        let fm = FileManager.default
        let accountsDir = baseDir.appendingPathComponent("accounts", isDirectory: true)

        for dir in [baseDir, accountsDir] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try? fm.setAttributes([
                .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
                .posixPermissions: 0o700
            ], ofItemAtPath: dir.path)
        }

        for excludedURL in [baseDir, accountsDir] {
            var targetURL = excludedURL
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? targetURL.setResourceValues(values)
        }
    }

    static func loadOrCreateMasterKey(baseDir: URL) -> VaultKeyResolution {
        let fallbackURL = baseDir.appendingPathComponent(fallbackFileName)
        let keychainRead = readKeychainKey()

        switch keychainRead.status {
        case errSecSuccess:
            if let keyData = keychainRead.data, keyData.count == keyLength {
                try? FileManager.default.removeItem(at: fallbackURL)
                return VaultKeyResolution(hexKey: hexString(from: keyData), mode: .iosKeychain)
            }
            deleteKeychainKeyIfPresent()

        case errSecItemNotFound:
            break

        default:
            DebugLogger.log("Vault key Keychain read fallback (OSStatus \(keychainRead.status))")
            let fallbackData = loadOrCreateFallbackKey(at: fallbackURL)
            return VaultKeyResolution(hexKey: hexString(from: fallbackData), mode: .localProtectedFile)
        }

        let candidateKey = readValidFallbackKey(at: fallbackURL) ?? generateRandomKeyData()
        let saveStatus = saveKeychainKey(candidateKey)
        if saveStatus == errSecSuccess {
            try? FileManager.default.removeItem(at: fallbackURL)
            return VaultKeyResolution(hexKey: hexString(from: candidateKey), mode: .iosKeychain)
        }

        DebugLogger.log("Vault key Keychain write fallback (OSStatus \(saveStatus))")
        persistFallbackKey(candidateKey, to: fallbackURL)
        return VaultKeyResolution(hexKey: hexString(from: candidateKey), mode: .localProtectedFile)
    }

    private static func readKeychainKey() -> (status: OSStatus, data: Data?) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: accountName,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result as? Data)
    }

    private static func saveKeychainKey(_ data: Data) -> OSStatus {
        deleteKeychainKeyIfPresent()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: accountName,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
            kSecValueData as String: data
        ]
        return SecItemAdd(query as CFDictionary, nil)
    }

    private static func deleteKeychainKeyIfPresent() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: accountName,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any
        ]
        SecItemDelete(query as CFDictionary)
    }

    private static func readValidFallbackKey(at url: URL) -> Data? {
        guard let data = try? Data(contentsOf: url), data.count == keyLength else {
            return nil
        }
        return data
    }

    private static func loadOrCreateFallbackKey(at url: URL) -> Data {
        if let existing = readValidFallbackKey(at: url) {
            protectFallbackFile(at: url)
            return existing
        }
        let generated = generateRandomKeyData()
        persistFallbackKey(generated, to: url)
        return generated
    }

    private static func persistFallbackKey(_ data: Data, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        protectFallbackFile(at: url)
    }

    private static func protectFallbackFile(at url: URL) {
        try? FileManager.default.setAttributes([
            .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
            .posixPermissions: 0o600
        ], ofItemAtPath: url.path)
        var targetURL = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? targetURL.setResourceValues(values)
    }

    private static func generateRandomKeyData() -> Data {
        var bytes = Data(count: keyLength)
        let status = bytes.withUnsafeMutableBytes { buf in
            SecRandomCopyBytes(kSecRandomDefault, keyLength, buf.baseAddress!)
        }
        if status == errSecSuccess {
            return bytes
        }
        // Fallback random bytes if SecRandomCopyBytes fails unexpectedly
        var fallback = Data(capacity: keyLength)
        for _ in 0..<keyLength {
            fallback.append(UInt8.random(in: 0...UInt8.max))
        }
        return fallback
    }

    private static func hexString(from data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}

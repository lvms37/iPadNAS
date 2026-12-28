import Foundation
import CryptoKit
import Security

final class AuthManager {
    private let passwordHashKey = "com.local.ipadnas.passwordHash"
    private let passwordSaltKey = "com.local.ipadnas.passwordSalt"
    private let sessionsKey = "com.local.ipadnas.sessions"

    private let lock = NSLock()
    private var sessions: [String: Date] = [:]
    private var failedAttempts: [String: (count: Int, lockedUntil: Date?)] = [:]

    private let sessionTTL: TimeInterval = 60 * 60 * 24 * 30 // 30 days
    private let maxFailedAttempts = 5
    private let lockoutDuration: TimeInterval = 30

    init() {
        loadSessions()
    }

    var isPasswordConfigured: Bool {
        readKeychainString(key: passwordHashKey) != nil &&
        readKeychainString(key: passwordSaltKey) != nil
    }

    func setPassword(_ password: String) {
        let salt = randomHex(bytes: 16)
        let hash = hashPassword(password, salt: salt)
        saveKeychainString(key: passwordSaltKey, value: salt)
        saveKeychainString(key: passwordHashKey, value: hash)

        // Invalidate old sessions when password changes
        lock.lock()
        sessions.removeAll()
        persistSessionsLocked()
        lock.unlock()
    }

    func verifyPassword(_ password: String, clientKey: String) -> (ok: Bool, retryAfter: Int?) {
        lock.lock()
        defer { lock.unlock() }

        if let record = failedAttempts[clientKey],
           let lockedUntil = record.lockedUntil,
           lockedUntil > Date() {
            let remaining = max(1, Int(ceil(lockedUntil.timeIntervalSinceNow)))
            return (false, remaining)
        }

        guard let salt = readKeychainString(key: passwordSaltKey),
              let expectedHash = readKeychainString(key: passwordHashKey) else {
            return (false, nil)
        }

        let actualHash = hashPassword(password, salt: salt)
        if constantTimeEqual(actualHash, expectedHash) {
            failedAttempts.removeValue(forKey: clientKey)
            return (true, nil)
        }

        let previous = failedAttempts[clientKey]?.count ?? 0
        let newCount = previous + 1
        if newCount >= maxFailedAttempts {
            failedAttempts[clientKey] = (newCount, Date().addingTimeInterval(lockoutDuration))
            return (false, Int(lockoutDuration))
        } else {
            failedAttempts[clientKey] = (newCount, nil)
            return (false, nil)
        }
    }

    func createSession() -> String {
        let token = randomHex(bytes: 32)
        lock.lock()
        cleanupExpiredLocked()
        sessions[token] = Date().addingTimeInterval(sessionTTL)
        persistSessionsLocked()
        lock.unlock()
        return token
    }

    func validateSession(_ token: String?) -> Bool {
        guard let token = token, !token.isEmpty else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard let expiry = sessions[token] else { return false }
        if expiry <= Date() {
            sessions.removeValue(forKey: token)
            persistSessionsLocked()
            return false
        }
        return true
    }

    func revokeSession(_ token: String?) {
        guard let token = token else { return }
        lock.lock()
        sessions.removeValue(forKey: token)
        persistSessionsLocked()
        lock.unlock()
    }

    func revokeAllSessions() {
        lock.lock()
        sessions.removeAll()
        persistSessionsLocked()
        lock.unlock()
    }

    // MARK: - Helpers

    private func hashPassword(_ password: String, salt: String) -> String {
        // Iterated SHA-256 stretching with salt (no external deps needed)
        var data = Data((salt + ":" + password).utf8)
        for _ in 0..<10_000 {
            let digest = SHA256.hash(data: data)
            data = Data(digest)
        }
        return data.map { String(format: "%02x", $0) }.joined()
    }

    private func randomHex(bytes: Int) -> String {
        var buffer = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes, &buffer)
        return buffer.map { String(format: "%02x", $0) }.joined()
    }

    private func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<aBytes.count {
            diff |= aBytes[i] ^ bBytes[i]
        }
        return diff == 0
    }

    private func cleanupExpiredLocked() {
        let now = Date()
        sessions = sessions.filter { $0.value > now }
    }

    private func loadSessions() {
        guard let data = UserDefaults.standard.data(forKey: sessionsKey),
              let decoded = try? JSONDecoder().decode([String: Date].self, from: data) else {
            return
        }
        lock.lock()
        sessions = decoded
        cleanupExpiredLocked()
        lock.unlock()
    }

    private func persistSessionsLocked() {
        if let data = try? JSONEncoder().encode(sessions) {
            UserDefaults.standard.set(data, forKey: sessionsKey)
        }
    }

    // MARK: - Keychain

    private func saveKeychainString(key: String, value: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(query as CFDictionary)
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(attributes as CFDictionary, nil)
    }

    private func readKeychainString(key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

import Foundation
import CryptoKit

enum KeyAuthError: LocalizedError {
    case message(String)
    case network(String)

    var errorDescription: String? {
        switch self {
        case .message(let m): return m
        case .network(let m): return m
        }
    }
}

private struct FirebaseKeyRecord: Codable {
    var deviceId: String?
    var activatedAt: Double?
}

final class KeyAuthService {
    static let shared = KeyAuthService()

    private lazy var validHashes: Set<String> = {
        guard let url = Bundle.main.url(forResource: "ValidKeyHashes", withExtension: "json")
            ?? Bundle.main.url(forResource: "ValidKeyHashes", withExtension: "json", subdirectory: "Resources") else {
            return []
        }
        guard let data = try? Data(contentsOf: url),
              let arr = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return Set(arr.map { $0.lowercased() })
    }()

    private init() {}

    func sha256Hex(_ raw: String) -> String {
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    func isValidKeyLocally(_ key: String) -> Bool {
        let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalized.isEmpty else { return false }
        return validHashes.contains(sha256Hex(normalized))
    }

    func activate(key rawKey: String, deviceId: String) async throws -> String {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !key.isEmpty else {
            throw KeyAuthError.message("Vui lòng nhập Key kích hoạt.")
        }
        guard isValidKeyLocally(key) else {
            throw KeyAuthError.message("Key không tồn tại hoặc không hợp lệ.")
        }

        let fbBase = RuntimeSecrets.firebaseDbURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fbBase.isEmpty {
            try await bindFirebaseKey(baseURL: fbBase, key: key, deviceId: deviceId)
        }
        return key
    }

    func verify(key rawKey: String, deviceId: String) async throws {
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard isValidKeyLocally(key) else {
            throw KeyAuthError.message("Key không hợp lệ.")
        }

        let fbBase = RuntimeSecrets.firebaseDbURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !fbBase.isEmpty {
            try await checkFirebaseKey(baseURL: fbBase, key: key, deviceId: deviceId)
        }
    }

    private func firebaseKeyURL(baseURL: String, key: String) throws -> URL {
        var clean = baseURL
        while clean.hasSuffix("/") { clean.removeLast() }
        let safeKey = key.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? key
        guard let url = URL(string: "\(clean)/keys/\(safeKey).json") else {
            throw KeyAuthError.network("URL Firebase không hợp lệ.")
        }
        return url
    }

    private func bindFirebaseKey(baseURL: String, key: String, deviceId: String) async throws {
        let url = try firebaseKeyURL(baseURL: baseURL, key: key)
        let (data, resp): (Data, URLResponse)
        do {
            (data, resp) = try await URLSession.shared.data(from: url)
        } catch {
            throw KeyAuthError.network("Không kiểm tra được Key trực tuyến: \(error.localizedDescription)")
        }

        let code = (resp as? HTTPURLResponse)?.statusCode ?? 500
        guard (200..<300).contains(code) else {
            throw KeyAuthError.network("Lỗi kết nối máy chủ xác thực Key (HTTP \(code)).")
        }

        let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "null"
        if str != "null", let rec = try? JSONDecoder().decode(FirebaseKeyRecord.self, from: data) {
            if let bound = rec.deviceId, !bound.isEmpty {
                if bound == deviceId {
                    return
                }
                throw KeyAuthError.message("Key này đã kích hoạt trên iPhone khác.")
            }
        }

        var patchReq = URLRequest(url: url)
        patchReq.httpMethod = "PATCH"
        patchReq.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let payload = FirebaseKeyRecord(deviceId: deviceId, activatedAt: Date().timeIntervalSince1970 * 1000.0)
        patchReq.httpBody = try JSONEncoder().encode(payload)

        let (_, patchResp) = try await URLSession.shared.data(for: patchReq)
        let pCode = (patchResp as? HTTPURLResponse)?.statusCode ?? 500
        guard (200..<300).contains(pCode) else {
            throw KeyAuthError.network("Không lưu được kích hoạt Key (HTTP \(pCode)).")
        }
    }

    private func checkFirebaseKey(baseURL: String, key: String, deviceId: String) async throws {
        let url = try firebaseKeyURL(baseURL: baseURL, key: key)
        let (data, resp): (Data, URLResponse)
        do {
            (data, resp) = try await URLSession.shared.data(from: url)
        } catch {
            throw KeyAuthError.network("Mất kết nối kiểm tra Key.")
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 500
        guard (200..<300).contains(code) else {
            throw KeyAuthError.network("HTTP \(code)")
        }

        let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "null"
        guard str != "null", let rec = try? JSONDecoder().decode(FirebaseKeyRecord.self, from: data) else {
            throw KeyAuthError.message("Key chưa kích hoạt trên thiết bị này.")
        }
        if rec.deviceId != deviceId {
            throw KeyAuthError.message("Key này đã được kích hoạt trên iPhone khác.")
        }
    }
}

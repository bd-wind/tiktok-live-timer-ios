import Foundation

enum APIError: LocalizedError {
    case authError(String)
    case serverError(String)
    case networkError(String)

    var errorDescription: String? {
        switch self {
        case .authError(let msg): return msg
        case .serverError(let msg): return msg
        case .networkError(let msg): return msg
        }
    }
}

private struct ActivateRequestBody: Encodable {
    let key: String
    let deviceId: String
}

private struct ConnectRequestBody: Encodable {
    let username: String
}

private struct TimerControlBody: Encodable {
    let action: String
    let seconds: Int?
    let saveDefault: Bool?
}

private struct SyncConfigBody: Encodable {
    let action: String
    let username: String
    let defaultSeconds: Double
    let rules: [GiftRule]
    let interactions: InteractionsConfig
    let timer: TimerSyncPayload

    struct TimerSyncPayload: Encodable {
        let remainingMs: Double
        let running: Bool
    }
}

private struct SaveRuleBody: Encodable {
    let giftId: Int
    let giftName: String
    let giftIcon: String
    let diamondCount: Int
    let deltaSeconds: Int
    let soundId: String
}

private struct SaveInteractionsBody: Encodable {
    let like: LikeConfig?
    let follow: FollowConfig?
    let share: ShareConfig?
}

private struct UploadSoundBody: Encodable {
    let fileName: String
    let dataBase64: String
}

private struct TestEventBody: Encodable {
    let type: String
    let giftId: Int?
    let count: Int?
    let likeCount: Int?
}

final class APIClient {
    static let shared = APIClient()

    private let session: URLSession
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    private init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 35
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: cfg)
    }

    func makeURL(baseURL: String, path: String) throws -> URL {
        if path.lowercased().hasPrefix("http://") || path.lowercased().hasPrefix("https://") {
            if let url = URL(string: path) { return url }
        }
        let cleanBase = KeychainService.shared.normalizeServerURL(baseURL)
        let cleanPath = path.hasPrefix("/") ? path : "/" + path
        guard let url = URL(string: cleanBase + cleanPath) else {
            throw APIError.networkError("Địa chỉ server không hợp lệ: \(cleanBase)")
        }
        return url
    }

    private func send<T: Decodable>(
        baseURL: String,
        path: String,
        method: String = "GET",
        key: String,
        deviceId: String,
        bodyData: Data? = nil
    ) async throws -> T {
        let url = try makeURL(baseURL: baseURL, path: path)
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !key.isEmpty {
            req.setValue(key, forHTTPHeaderField: "X-App-Key")
        }
        if !deviceId.isEmpty {
            req.setValue(deviceId, forHTTPHeaderField: "X-Device-Id")
        }
        req.httpBody = bodyData

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw APIError.networkError("Không kết nối được server: \(error.localizedDescription)")
        }

        let status = (response as? HTTPURLResponse)?.statusCode ?? 500
        if status >= 400 {
            if let env = try? decoder.decode(APIErrorEnvelope.self, from: data) {
                let msg = env.error ?? "Lỗi HTTP \(status)"
                if env.authError == true || status == 401 || status == 403 {
                    throw APIError.authError(msg)
                }
                throw APIError.serverError(msg)
            }
            throw APIError.serverError("Lỗi máy chủ (HTTP \(status))")
        }

        if let env = try? decoder.decode(APIErrorEnvelope.self, from: data), env.ok == false {
            let msg = env.error ?? "Yêu cầu thất bại"
            if env.authError == true {
                throw APIError.authError(msg)
            }
            throw APIError.serverError(msg)
        }

        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.serverError("Dữ liệu phản hồi không đúng định dạng.")
        }
    }

    func activateKey(baseURL: String, key: String, deviceId: String) async throws -> ActivateResponse {
        let body = try encoder.encode(ActivateRequestBody(key: key, deviceId: deviceId))
        return try await send(baseURL: baseURL, path: "/api/auth/activate", method: "POST", key: key, deviceId: deviceId, bodyData: body)
    }

    func verifyKey(baseURL: String, key: String, deviceId: String) async throws -> VerifyResponse {
        return try await send(baseURL: baseURL, path: "/api/auth/verify", method: "GET", key: key, deviceId: deviceId)
    }

    func fetchState(baseURL: String, key: String, deviceId: String) async throws -> WorkspaceState {
        return try await send(baseURL: baseURL, path: "/api/state", method: "GET", key: key, deviceId: deviceId)
    }

    func fetchGifts(baseURL: String, key: String, deviceId: String, refresh: Bool) async throws -> [GiftItem] {
        let path = refresh ? "/api/gifts?refresh=1" : "/api/gifts"
        let res: GiftsResponse = try await send(baseURL: baseURL, path: path, method: "GET", key: key, deviceId: deviceId)
        return res.gifts ?? []
    }

    func fetchSounds(baseURL: String, key: String, deviceId: String) async throws -> [SoundItem] {
        let res: SoundsResponse = try await send(baseURL: baseURL, path: "/api/sounds", method: "GET", key: key, deviceId: deviceId)
        return res.sounds ?? []
    }

    func downloadData(baseURL: String, pathOrURL: String, key: String, deviceId: String) async throws -> Data {
        let url = try makeURL(baseURL: baseURL, path: pathOrURL)
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue(key, forHTTPHeaderField: "X-App-Key")
        req.setValue(deviceId, forHTTPHeaderField: "X-Device-Id")
        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 500
        guard (200..<300).contains(code) else {
            throw APIError.serverError("Không tải được file âm thanh (HTTP \(code))")
        }
        return data
    }

    func uploadSound(baseURL: String, key: String, deviceId: String, fileName: String, data: Data) async throws -> UploadSoundResponse {
        let body = try encoder.encode(UploadSoundBody(fileName: fileName, dataBase64: data.base64EncodedString()))
        return try await send(baseURL: baseURL, path: "/api/sounds/upload", method: "POST", key: key, deviceId: deviceId, bodyData: body)
    }

    func timerControl(baseURL: String, key: String, deviceId: String, action: String, seconds: Int? = nil, saveDefault: Bool? = nil) async throws -> WorkspaceState {
        let body = try encoder.encode(TimerControlBody(action: action, seconds: seconds, saveDefault: saveDefault))
        let res: TimerControlResponse = try await send(baseURL: baseURL, path: "/api/timer/control", method: "POST", key: key, deviceId: deviceId, bodyData: body)
        guard let st = res.state else {
            throw APIError.serverError("Không nhận được trạng thái đồng hồ mới.")
        }
        return st
    }

    func syncWorkspace(baseURL: String, key: String, deviceId: String, backup: LocalWorkspaceBackup) async throws -> WorkspaceState {
        let payload = SyncConfigBody(
            action: "sync-config",
            username: backup.username,
            defaultSeconds: backup.defaultSeconds,
            rules: backup.rules,
            interactions: backup.interactions,
            timer: SyncConfigBody.TimerSyncPayload(remainingMs: backup.remainingMs, running: backup.running)
        )
        let body = try encoder.encode(payload)
        let res: TimerControlResponse = try await send(baseURL: baseURL, path: "/api/timer/control", method: "POST", key: key, deviceId: deviceId, bodyData: body)
        guard let st = res.state else {
            throw APIError.serverError("Không thể đồng bộ cấu hình.")
        }
        return st
    }

    func connectTikTok(baseURL: String, key: String, deviceId: String, username: String) async throws -> TikTokState {
        let body = try encoder.encode(ConnectRequestBody(username: username))
        let res: ConnectResponse = try await send(baseURL: baseURL, path: "/api/tiktok/connect", method: "POST", key: key, deviceId: deviceId, bodyData: body)
        return res.tiktok ?? TikTokState(status: "connected", username: username, roomId: "", viewerCount: 0, error: "")
    }

    func disconnectTikTok(baseURL: String, key: String, deviceId: String) async throws -> TikTokState {
        let body = "{}".data(using: .utf8)
        let res: ConnectResponse = try await send(baseURL: baseURL, path: "/api/tiktok/disconnect", method: "POST", key: key, deviceId: deviceId, bodyData: body)
        return res.tiktok ?? TikTokState(status: "disconnected", username: "", roomId: "", viewerCount: 0, error: "")
    }

    func saveGiftRule(baseURL: String, key: String, deviceId: String, rule: GiftRule) async throws -> [GiftRule] {
        let body = try encoder.encode(SaveRuleBody(
            giftId: rule.giftId,
            giftName: rule.giftName,
            giftIcon: rule.giftIcon,
            diamondCount: rule.diamondCount,
            deltaSeconds: rule.deltaSeconds,
            soundId: rule.soundId
        ))
        let res: RulesResponse = try await send(baseURL: baseURL, path: "/api/rules", method: "POST", key: key, deviceId: deviceId, bodyData: body)
        return res.rules ?? []
    }

    func deleteGiftRule(baseURL: String, key: String, deviceId: String, giftId: Int) async throws -> [GiftRule] {
        let res: RulesResponse = try await send(baseURL: baseURL, path: "/api/rules/\(giftId)", method: "DELETE", key: key, deviceId: deviceId)
        return res.rules ?? []
    }

    func saveInteractions(baseURL: String, key: String, deviceId: String, like: LikeConfig? = nil, follow: FollowConfig? = nil, share: ShareConfig? = nil) async throws -> InteractionsConfig {
        let body = try encoder.encode(SaveInteractionsBody(like: like, follow: follow, share: share))
        let res: InteractionsResponse = try await send(baseURL: baseURL, path: "/api/interactions", method: "POST", key: key, deviceId: deviceId, bodyData: body)
        return res.interactions ?? .default
    }

    func sendTestEvent(baseURL: String, key: String, deviceId: String, type: String, giftId: Int? = nil, count: Int? = nil, likeCount: Int? = nil) async throws {
        let body = try encoder.encode(TestEventBody(type: type, giftId: giftId, count: count, likeCount: likeCount))
        let _: TimerControlResponse = try await send(baseURL: baseURL, path: "/api/test-event", method: "POST", key: key, deviceId: deviceId, bodyData: body)
    }
}

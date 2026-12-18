import Foundation

enum TikTokLiveError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let m): return m
        }
    }
}

private struct RawTikTokGiftResponse: Decodable {
    let data: RawGiftContainer?

    struct RawGiftContainer: Decodable {
        let gifts: [RawGiftItem]?
    }

    struct RawGiftImage: Decodable {
        let url_list: [String]?
    }

    struct RawGiftItem: Decodable {
        let id: Int?
        let name: String?
        let diamond_count: Int?
        let type: Int?
        let combo: Bool?
        let is_displayed_on_panel: Bool?
        let image: RawGiftImage?
        let icon: RawGiftImage?
    }
}

private struct EulerRoomIdResponse: Decodable {
    let ok: Bool?
    let room_id: String?
    let message: String?
}

struct LiveConnectResult {
    let roomId: String
    let initialViewers: Int
}

final class TikTokLiveDirectClient: NSObject, URLSessionWebSocketDelegate {
    var onGift: ((ProtoGiftEvent) -> Void)?
    var onLike: ((ProtoLikeEvent) -> Void)?
    var onSocial: ((ProtoSocialEvent) -> Void)?
    var onChat: ((ProtoChatEvent) -> Void)?
    var onMember: ((ProtoMemberEvent) -> Void)?
    var onViewerCount: ((Int) -> Void)?
    var onStreamEnd: ((String) -> Void)?
    var onDisconnected: ((String) -> Void)?

    private let browserUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/129.0.0.0 Safari/537.36"
    private let browserVersionParam = "5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/129.0.0.0 Safari/537.36"
    private let eulerClientUserAgent = "tiktok-live-connector/2.6.0 darwin"
    private let httpSession: URLSession

    private var wsSession: URLSession?
    private var wsTask: URLSessionWebSocketTask?
    private let hbQueue = DispatchQueue(label: "com.tiktoktimer.ws.hb")
    private var heartbeatSource: DispatchSourceTimer?
    private var openContinuation: CheckedContinuation<Void, Error>?
    private let contLock = NSLock()
    private var isManualDisconnect = false
    private var currentRoomId: Int64 = 0
    private var seqId: Int64 = 1
    private var lastMessageAt: TimeInterval = 0

    override init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 18
        cfg.timeoutIntervalForResource = 0
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        self.httpSession = URLSession(configuration: cfg)
        super.init()
    }

    deinit {
        disconnect(reason: nil)
    }

    private static let rfc3986Unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    private func percentEncodeQuery(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: Self.rfc3986Unreserved) ?? value
    }

    private func buildQueryString(_ items: [(String, String)]) -> String {
        items.map { "\(percentEncodeQuery($0.0))=\(percentEncodeQuery($0.1))" }
            .joined(separator: "&")
    }

    private func upsertQueryParam(_ items: inout [(String, String)], key: String, value: String) {
        if let idx = items.firstIndex(where: { $0.0 == key }) {
            items[idx].1 = value
        } else {
            items.append((key, value))
        }
    }

    // MARK: - Fetch Full TikTok Gift Catalog
    func fetchAvailableGifts() async throws -> [GiftItem] {
        guard let url = URL(string: "https://webcast.tiktok.com/webcast/gift/list/?aid=1988&app_language=vi-VN&web_language=vi-VN") else {
            throw TikTokLiveError.message("URL API quà tặng không hợp lệ.")
        }
        var req = URLRequest(url: url)
        req.setValue("vi-VN,vi;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")

        let (data, response) = try await httpSession.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 500
        guard (200..<300).contains(code) else {
            throw TikTokLiveError.message("Không tải được quà tặng TikTok (HTTP \(code)).")
        }

        let decoded = try JSONDecoder().decode(RawTikTokGiftResponse.self, from: data)
        let rawGifts = decoded.data?.gifts ?? []
        var byId: [Int: GiftItem] = [:]

        for g in rawGifts {
            guard let id = g.id, id > 0,
                  let name = g.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { continue }

            var urls: [String] = []
            for u in (g.image?.url_list ?? []) + (g.icon?.url_list ?? []) {
                if u.hasPrefix("http") && !urls.contains(u) {
                    urls.append(u)
                }
            }

            let icon = urls.first ?? ""
            let coins = g.diamond_count ?? 0
            let onPanel = (g.is_displayed_on_panel ?? true)
            let typeVal = g.type ?? 0
            let comboVal = g.combo ?? (typeVal == 1)

            if let existing = byId[id] {
                if (existing.onPanel ?? true) == false && onPanel {
                    byId[id] = GiftItem(
                        id: id,
                        name: name,
                        diamondCount: coins,
                        icon: icon,
                        iconUrls: urls,
                        onPanel: onPanel,
                        type: typeVal,
                        combo: comboVal
                    )
                }
            } else {
                byId[id] = GiftItem(
                    id: id,
                    name: name,
                    diamondCount: coins,
                    icon: icon,
                    iconUrls: urls,
                    onPanel: onPanel,
                    type: typeVal,
                    combo: comboVal
                )
            }
        }

        return byId.values.sorted { a, b in
            let ap = a.onPanel ?? true
            let bp = b.onPanel ?? true
            if ap != bp { return ap }
            if a.diamondCount != b.diamondCount { return a.diamondCount < b.diamondCount }
            return a.name.localizedCompare(b.name) == .orderedAscending
        }
    }

    // MARK: - Connect Direct TikTok LIVE WebSocket
    func connect(rawUsername: String) async throws -> LiveConnectResult {
        let username = rawUsername
            .replacingOccurrences(of: "https://www.tiktok.com/", with: "")
            .replacingOccurrences(of: "/live", with: "")
            .replacingOccurrences(of: "@", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !username.isEmpty else {
            throw TikTokLiveError.message("Vui lòng nhập ID TikTok cần kết nối.")
        }

        disconnect(reason: nil)
        isManualDisconnect = false

        // Bước 1: Lấy Room ID + số người xem ban đầu (TikTok API Live -> HTML -> EulerStream)
        let resolved = try await resolveRoomId(username: username)
        var roomIdStr = resolved.roomId

        // Bước 2: Xin WebSocket URL đã ký từ EulerStream kèm API Key ẩn
        let (fetchRes, anonCookie, overrideRoomId) = try await fetchSignedWebSocket(roomId: roomIdStr)
        if let ov = overrideRoomId, !ov.isEmpty {
            roomIdStr = ov
        }
        guard !fetchRes.cursor.isEmpty, !fetchRes.pushServer.isEmpty else {
            throw TikTokLiveError.message("Phản hồi ký WebSocket từ EulerStream thiếu thông số kết nối.")
        }
        guard let numericRoomId = Int64(roomIdStr) else {
            throw TikTokLiveError.message("Room ID không hợp lệ: \(roomIdStr)")
        }

        self.currentRoomId = numericRoomId
        self.seqId = 1

        // Bước 3: Mở WebSocket trực tiếp tới máy chủ TikTok LIVE
        let wsURL = try buildWebSocketURL(pushServer: fetchRes.pushServer, roomId: roomIdStr, fetchRes: fetchRes)
        var wsReq = URLRequest(url: wsURL)
        wsReq.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        wsReq.setValue("https://www.tiktok.com", forHTTPHeaderField: "Origin")
        if !anonCookie.isEmpty {
            wsReq.setValue(anonCookie, forHTTPHeaderField: "Cookie")
        }

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 0
        cfg.httpShouldSetCookies = false
        cfg.httpCookieStorage = nil
        let newWsSession = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        self.wsSession = newWsSession

        let task = newWsSession.webSocketTask(with: wsReq)
        task.maximumMessageSize = 4 * 1024 * 1024
        self.wsTask = task

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.contLock.lock()
            self.openContinuation = cont
            self.contLock.unlock()
            task.resume()
        }

        self.lastMessageAt = Date().timeIntervalSince1970
        let enterUniqueId = Int64.random(in: 100_000_000...9_999_999_999_999)
        let enterFrame = ProtoWebcastFrames.encodeImEnterRoom(roomId: numericRoomId, enterUniqueId: enterUniqueId)
        try? await task.send(.data(enterFrame))

        startHeartbeatLoop(for: task)
        receiveLoop(for: task)

        return LiveConnectResult(roomId: roomIdStr, initialViewers: resolved.initialViewers)
    }

    func disconnect(reason: String? = nil) {
        isManualDisconnect = (reason == nil)
        heartbeatSource?.cancel()
        heartbeatSource = nil

        contLock.lock()
        let cont = openContinuation
        openContinuation = nil
        contLock.unlock()
        if let cont = cont {
            cont.resume(throwing: TikTokLiveError.message(reason ?? "Đã hủy kết nối."))
        }

        let oldTask = wsTask
        let oldSession = wsSession
        wsTask = nil
        wsSession = nil

        oldTask?.cancel(with: .goingAway, reason: nil)
        oldSession?.invalidateAndCancel()

        if let reason = reason, oldTask != nil {
            DispatchQueue.main.async { [weak self] in
                self?.onDisconnected?(reason)
            }
        }
    }

    // MARK: - Resolve Room ID
    private func resolveRoomId(username: String) async throws -> LiveConnectResult {
        if let res = try? await resolveRoomIdFromTikTokApi(username: username), !res.roomId.isEmpty {
            return res
        }
        if let res = try? await resolveRoomIdFromHtml(username: username), !res.roomId.isEmpty {
            return res
        }
        return try await resolveRoomIdFromEuler(username: username)
    }

    private func resolveRoomIdFromHtml(username: String) async throws -> LiveConnectResult? {
        guard let url = URL(string: "https://www.tiktok.com/@\(percentEncodeQuery(username))/live") else { return nil }
        var req = URLRequest(url: url)
        req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("vi-VN,vi;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        req.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")

        let (data, _) = try await httpSession.data(for: req)
        guard let html = String(data: data, encoding: .utf8),
              let startRange = html.range(of: "<script id=\"SIGI_STATE\" type=\"application/json\">"),
              let endRange = html.range(of: "</script>", range: startRange.upperBound..<html.endIndex) else {
            return nil
        }

        let jsonStr = String(html[startRange.upperBound..<endRange.lowerBound])
        guard let jsonData = jsonStr.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let liveRoom = root["LiveRoom"] as? [String: Any],
              let info = liveRoom["liveRoomUserInfo"] as? [String: Any],
              let user = info["user"] as? [String: Any],
              let roomId = user["roomId"] as? String,
              !roomId.isEmpty else {
            return nil
        }
        let viewers = ((info["liveRoom"] as? [String: Any])?["liveRoomStats"] as? [String: Any])?["userCount"] as? NSNumber
        return LiveConnectResult(roomId: roomId, initialViewers: viewers?.intValue ?? 0)
    }

    private func resolveRoomIdFromTikTokApi(username: String) async throws -> LiveConnectResult? {
        let qs = buildQueryString([
            ("aid", "1988"),
            ("app_language", "vi-VN"),
            ("webcast_language", "vi-VN"),
            ("uniqueId", username),
            ("sourceType", "54")
        ])
        guard let url = URL(string: "https://www.tiktok.com/api-live/user/room/?\(qs)") else { return nil }
        var req = URLRequest(url: url)
        req.setValue(browserUserAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.tiktok.com/", forHTTPHeaderField: "Referer")

        let (data, _) = try await httpSession.data(for: req)
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataObj = root["data"] as? [String: Any],
              let user = dataObj["user"] as? [String: Any],
              let roomId = user["roomId"] as? String,
              !roomId.isEmpty else {
            return nil
        }
        let viewers = ((dataObj["liveRoom"] as? [String: Any])?["liveRoomStats"] as? [String: Any])?["userCount"] as? NSNumber
        return LiveConnectResult(roomId: roomId, initialViewers: viewers?.intValue ?? 0)
    }

    private func resolveRoomIdFromEuler(username: String) async throws -> LiveConnectResult {
        let encodedUser = percentEncodeQuery(username)
        guard let url = URL(string: "https://api.eulerstream.com/webcast/anchors/\(encodedUser)/room_id") else {
            throw TikTokLiveError.message("ID TikTok không hợp lệ.")
        }
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(eulerClientUserAgent, forHTTPHeaderField: "User-Agent")
        let apiKey = RuntimeSecrets.eulerApiKey
        if !apiKey.isEmpty {
            req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        }

        let (data, response) = try await httpSession.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 500
        if code == 429 {
            throw TikTokLiveError.message("EulerStream tạm giới hạn tốc độ (429). Vui lòng thử lại sau vài giây.")
        }
        if code >= 400 {
            throw TikTokLiveError.message("Không tìm thấy kênh @\(username) hoặc kênh chưa bật LIVE (HTTP \(code)).")
        }

        let decoded = try JSONDecoder().decode(EulerRoomIdResponse.self, from: data)
        if let rid = decoded.room_id, !rid.isEmpty {
            return LiveConnectResult(roomId: rid, initialViewers: 0)
        }
        throw TikTokLiveError.message(decoded.message ?? "Kênh @\(username) hiện chưa phát LIVE.")
    }

    // MARK: - Fetch Signed WebSocket From EulerStream
    private func fetchSignedWebSocket(roomId: String) async throws -> (ProtoFetchResult, String, String?) {
        let qs = buildQueryString([
            ("client", "ttlive-node"),
            ("user_agent", browserUserAgent),
            ("client_enter", "true"),
            ("platform", "web")
        ])
        guard let url = URL(string: "https://api.eulerstream.com/webcast/rooms/\(percentEncodeQuery(roomId))/connect?\(qs)") else {
            throw TikTokLiveError.message("Không tạo được URL kết nối EulerStream.")
        }

        var req = URLRequest(url: url)
        req.setValue("application/protobuf,application/json", forHTTPHeaderField: "Accept")
        req.setValue(eulerClientUserAgent, forHTTPHeaderField: "User-Agent")
        let apiKey = RuntimeSecrets.eulerApiKey
        if !apiKey.isEmpty {
            req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        }

        let (data, response) = try await httpSession.data(for: req)
        guard let httpResp = response as? HTTPURLResponse else {
            throw TikTokLiveError.message("Lỗi kết nối tới EulerStream.")
        }

        if httpResp.statusCode == 429 {
            throw TikTokLiveError.message("EulerStream tạm giới hạn kết nối (429). Thử lại sau vài giây.")
        }
        if httpResp.statusCode == 402 {
            throw TikTokLiveError.message("API Key EulerStream chưa hỗ trợ yêu cầu này (402).")
        }
        if httpResp.statusCode != 200 {
            let errText = String(data: data, encoding: .utf8) ?? ""
            if errText.lowercased().contains("offline") || errText.lowercased().contains("ended") {
                throw TikTokLiveError.message("Kênh TikTok này hiện chưa phát LIVE (hoặc vừa tắt LIVE).")
            }
            throw TikTokLiveError.message("Lỗi ký kết nối EulerStream (HTTP \(httpResp.statusCode)). \(errText)")
        }

        let rawCookie = headerValue(httpResp, name: "x-set-tt-cookie") ?? ""
        let anonCookie = buildAnonymousCookieString(rawSetCookie: rawCookie)
        let overrideRoomId = headerValue(httpResp, name: "x-room-id")

        let fetchRes = ProtoFetchResult.decode(data)
        return (fetchRes, anonCookie, overrideRoomId)
    }

    private func headerValue(_ resp: HTTPURLResponse, name: String) -> String? {
        for (k, v) in resp.allHeaderFields {
            if let keyStr = k as? String, keyStr.caseInsensitiveCompare(name) == .orderedSame {
                return v as? String
            }
        }
        return nil
    }

    private func buildAnonymousCookieString(rawSetCookie: String) -> String {
        guard !rawSetCookie.isEmpty else { return "" }
        let blocked: Set<String> = ["sessionid", "sessionid_ss", "sid_tt", "sid_guard", "tt-target-idc"]
        let attrs: Set<String> = ["path", "domain", "expires", "max-age", "httponly", "secure", "samesite", "priority"]
        var pairs: [String: String] = [:]

        for segment in rawSetCookie.components(separatedBy: ";") {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            var name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespacesAndNewlines)
            if let comma = name.lastIndex(of: ",") {
                name = String(name[name.index(after: comma)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let val = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let low = name.lowercased()
            if !name.isEmpty && !attrs.contains(low) && !blocked.contains(low) {
                pairs[name] = val
            }
        }
        return pairs.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    }

    private func buildWebSocketURL(pushServer: String, roomId: String, fetchRes: ProtoFetchResult) throws -> URL {
        var params: [(String, String)] = [
            ("version_code", "180800"),
            ("aid", "1988"),
            ("app_language", "en"),
            ("app_name", "tiktok_web"),
            ("browser_platform", "Win32"),
            ("browser_language", "en-DE"),
            ("browser_name", "Mozilla"),
            ("browser_version", browserVersionParam),
            ("browser_online", "true"),
            ("cookie_enabled", "true"),
            ("tz_name", "Europe/Berlin"),
            ("device_platform", "web"),
            ("identity", "audience"),
            ("live_id", "12"),
            ("webcast_language", "en"),
            ("ws_direct", "0"),
            ("sup_ws_ds_opt", "1"),
            ("update_version_code", "2.0.0"),
            ("did_rule", "3"),
            ("screen_height", "1080"),
            ("screen_width", "1920"),
            ("heartbeat_duration", "0"),
            ("resp_content_type", "protobuf"),
            ("history_comment_count", "6"),
            ("client_enter", "1"),
            ("last_rtt", String(Int.random(in: 100...199))),
            ("User-Agent", browserUserAgent),
            ("compress", "gzip"),
            ("room_id", roomId),
            ("internal_ext", fetchRes.internalExt),
            ("cursor", fetchRes.cursor)
        ]
        for (k, v) in fetchRes.routeParams.sorted(by: { $0.key < $1.key }) where !v.isEmpty {
            upsertQueryParam(&params, key: k, value: v)
        }

        let sep = pushServer.contains("?") ? "&" : "?"
        let finalStr = "\(pushServer)\(sep)\(buildQueryString(params))&version_code=270000"
        guard let finalURL = URL(string: finalStr) else {
            throw TikTokLiveError.message("Địa chỉ WebSocket TikTok không hợp lệ.")
        }
        return finalURL
    }

    // MARK: - WebSocket Loop, Heartbeat & Message Routing
    private let timeLock = NSLock()

    private func markActivity() {
        timeLock.lock()
        lastMessageAt = Date().timeIntervalSince1970
        timeLock.unlock()
    }

    private func secondsSinceLastActivity() -> TimeInterval {
        timeLock.lock()
        let delta = Date().timeIntervalSince1970 - lastMessageAt
        timeLock.unlock()
        return delta
    }

    private func startHeartbeatLoop(for task: URLSessionWebSocketTask) {
        heartbeatSource?.cancel()
        markActivity()
        let timer = DispatchSource.makeTimerSource(queue: hbQueue)
        timer.schedule(deadline: .now() + 10.0, repeating: .seconds(10))
        timer.setEventHandler { [weak self, weak task] in
            guard let self = self, let task = task, self.wsTask === task else { return }
            self.sendHeartbeatIfOpen(for: task)
        }
        heartbeatSource = timer
        timer.resume()
    }

    private func sendHeartbeatIfOpen(for task: URLSessionWebSocketTask) {
        guard wsTask === task, currentRoomId > 0 else { return }
        if secondsSinceLastActivity() > 65.0 {
            disconnect(reason: "Mất phản hồi từ phòng TikTok LIVE.")
            return
        }
        let currentSeq = seqId
        seqId += 1
        let frame = ProtoWebcastFrames.encodeHeartbeat(roomId: currentRoomId, seqId: currentSeq)
        task.send(.data(frame)) { _ in }
        if currentSeq % 2 == 0 {
            task.sendPing { [weak self, weak task] error in
                guard error == nil, let self = self, let task = task, self.wsTask === task else { return }
                self.markActivity()
            }
        }
    }

    private func receiveLoop(for task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self = self, self.wsTask === task else { return }
            switch result {
            case .success(let message):
                self.markActivity()
                if case .data(let rawData) = message {
                    self.handleIncomingBinary(rawData, task: task)
                } else if case .string(let text) = message, let d = text.data(using: .utf8) {
                    self.handleIncomingBinary(d, task: task)
                }
                self.receiveLoop(for: task)
            case .failure(let error):
                if !self.isManualDisconnect {
                    self.disconnect(reason: "Ngắt kết nối TikTok LIVE: \(error.localizedDescription)")
                }
            }
        }
    }

    private func handleIncomingBinary(_ data: Data, task: URLSessionWebSocketTask) {
        guard self.wsTask === task else { return }
        let frame = ProtoPushFrame.decode(data)
        guard frame.payloadEncoding == "pb", !frame.payload.isEmpty else { return }

        let payloadData = GzipHelper.decompress(frame.payload) ?? frame.payload
        let fetchResult = ProtoFetchResult.decode(payloadData)

        if fetchResult.needAck, frame.logId != 0, !fetchResult.internalExt.isEmpty {
            let ack = ProtoWebcastFrames.encodeAck(logId: frame.logId, internalExt: fetchResult.internalExt)
            task.send(.data(ack)) { _ in }
        }

        for msg in fetchResult.messages {
            switch msg.method {
            case "WebcastGiftMessage":
                let ev = ProtoGiftEvent.decode(msg.payload)
                DispatchQueue.main.async { [weak self] in
                    self?.onGift?(ev)
                }
            case "WebcastLikeMessage":
                let ev = ProtoLikeEvent.decode(msg.payload)
                DispatchQueue.main.async { [weak self] in
                    self?.onLike?(ev)
                }
            case "WebcastSocialMessage":
                let ev = ProtoSocialEvent.decode(msg.payload)
                DispatchQueue.main.async { [weak self] in
                    self?.onSocial?(ev)
                }
            case "WebcastChatMessage":
                let ev = ProtoChatEvent.decode(msg.payload)
                DispatchQueue.main.async { [weak self] in
                    self?.onChat?(ev)
                }
            case "WebcastMemberMessage":
                let ev = ProtoMemberEvent.decode(msg.payload)
                DispatchQueue.main.async { [weak self] in
                    if ev.memberCount > 0 {
                        self?.onViewerCount?(ev.memberCount)
                    }
                    self?.onMember?(ev)
                }
            case "WebcastRoomUserSeqMessage":
                let ev = ProtoRoomUserEvent.decode(msg.payload)
                if ev.total > 0 {
                    DispatchQueue.main.async { [weak self] in
                        self?.onViewerCount?(ev.total)
                    }
                }
            case "WebcastControlMessage":
                let ev = ProtoControlEvent.decode(msg.payload)
                if ev.action == 3 || ev.action == 4 {
                    DispatchQueue.main.async { [weak self] in
                        self?.onStreamEnd?("Phiên LIVE trên TikTok đã kết thúc.")
                    }
                    disconnect(reason: nil)
                    return
                }
            default:
                break
            }
        }
    }

    // MARK: - URLSessionWebSocketDelegate
    private func consumeOpenContinuation() -> CheckedContinuation<Void, Error>? {
        contLock.lock()
        let cont = openContinuation
        openContinuation = nil
        contLock.unlock()
        return cont
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        guard webSocketTask === self.wsTask else { return }
        consumeOpenContinuation()?.resume(returning: ())
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        guard webSocketTask === self.wsTask else { return }
        if let cont = consumeOpenContinuation() {
            self.wsTask = nil
            self.wsSession?.invalidateAndCancel()
            self.wsSession = nil
            cont.resume(throwing: TikTokLiveError.message("WebSocket đóng kết nối (mã \(closeCode.rawValue))."))
        } else if !isManualDisconnect {
            disconnect(reason: "Mất kết nối tới phòng TikTok LIVE.")
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard task === self.wsTask else { return }
        if let error = error {
            if let cont = consumeOpenContinuation() {
                self.wsTask = nil
                self.wsSession?.invalidateAndCancel()
                self.wsSession = nil
                cont.resume(throwing: TikTokLiveError.message("Không mở được kết nối LIVE: \(error.localizedDescription)"))
            } else if !isManualDisconnect {
                disconnect(reason: "Lỗi kết nối TikTok LIVE: \(error.localizedDescription)")
            }
        }
    }
}

import Foundation
import SwiftUI
import AVFoundation

@MainActor
final class AppViewModel: ObservableObject {
    // Auth
    @Published var isAuthenticated = false
    @Published var isCheckingAuth = true
    @Published var activeKey = ""
    @Published var keyInput = ""
    @Published var keyError = ""
    let deviceId: String

    // Timer & Visual Effect
    @Published var clockText = "01:00:00"
    @Published var isRunning = false
    @Published var defaultSeconds: Double = 3600
    @Published var allowNegative = false
    @Published var activeEffect: TimerEffect?
    @Published var effectSequence = 0

    // TikTok Live
    @Published var usernameInput = ""
    @Published var tiktokState = TikTokState.empty
    @Published var isConnectingTikTok = false
    @Published var liveFeed: [LiveFeedItem] = []
    @Published var liveFeedVersion: Int = 0

    // Rules, Gifts, Sounds, Interactions
    @Published var rules: [GiftRule] = []
    @Published var allGifts: [GiftItem] = []
    @Published var isLoadingGifts = false
    @Published var giftsError = ""
    @Published var sounds: [SoundItem] = []
    @Published var customSounds: [SoundItem] = []
    @Published var interactions = InteractionsConfig.default

    // Toast
    @Published var toastMessage: String?

    let pipController = PiPClockController()
    private let liveClient = TikTokLiveDirectClient()
    private let windxEngine = WindXEventEngine()
    private let fifoPlayer = FIFOAudioPlayer.shared
    private let keychain = KeychainService.shared
    private let store = LocalWorkspaceStore.shared
    private let keyAuth = KeyAuthService.shared

    private let floorMs: Double = 60_000
    private var baseRemainingMs: Double = 3_600_000
    private var baseSyncedAt: TimeInterval = Date().timeIntervalSince1970
    private var lastActiveEffectTimestamp: TimeInterval = 0
    private var tickTimer: Timer?
    private var toastTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var reconnectAttempt = 0
    private var cachedGiftBadges: [PiPGiftBadge] = []
    private var lastFeedSocialTs: [String: Double] = [:]
    private var isBooted = false

    init() {
        FontHelper.registerBundledFonts()
        self.deviceId = keychain.getOrCreateDeviceId()
        self.sounds = store.builtInSounds()

        setupCallbacks()

        Task {
            await startupAuthCheck()
        }
    }

    private func displayName(from user: ProtoUser?) -> String {
        guard let u = user else { return "Người xem" }
        let nick = u.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        if !nick.isEmpty { return nick }
        let disp = u.displayId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !disp.isEmpty { return disp }
        if !u.id.isEmpty && u.id != "0" { return u.id }
        return "Người xem"
    }

    private func appendFeedItem(_ item: LiveFeedItem) {
        if item.kind == .gift && !item.streakKey.isEmpty {
            let searchStart = max(0, liveFeed.count - 40)
            for idx in stride(from: liveFeed.count - 1, through: searchStart, by: -1) {
                if liveFeed[idx].kind == .gift && liveFeed[idx].streakKey == item.streakKey {
                    liveFeed[idx].giftCount = max(liveFeed[idx].giftCount, item.giftCount)
                    liveFeed[idx].timestamp = item.timestamp
                    if !item.deltaBadge.isEmpty {
                        liveFeed[idx].deltaBadge = item.deltaBadge
                        liveFeed[idx].deltaIsPositive = item.deltaIsPositive
                    }
                    liveFeedVersion += 1
                    updateClockDisplayAndPiP()
                    return
                }
            }
        }
        liveFeed.append(item)
        if liveFeed.count > 250 {
            liveFeed.removeFirst(liveFeed.count - 250)
        }
        liveFeedVersion += 1
        updateClockDisplayAndPiP()
    }

    private func findRuleForGiftFeed(giftId: Int, rawName: String, resolvedName: String) -> GiftRule? {
        if giftId > 0, let byId = rules.first(where: { $0.giftId == giftId }) {
            return byId
        }
        let nRes = windxEngine.normalizeVnStr(resolvedName)
        let nRaw = windxEngine.normalizeVnStr(rawName)
        return rules.first { rule in
            let nRule = windxEngine.normalizeVnStr(rule.giftName)
            guard !nRule.isEmpty else { return false }
            return nRule == nRes || (!nRaw.isEmpty && nRule == nRaw)
        }
    }

    private func setupCallbacks() {
        pipController.onToggleRunningRequested = { [weak self] wantRunning in
            guard let self = self else { return }
            self.setTimerRunning(wantRunning)
        }

        liveClient.onGift = { [weak self] ev in
            guard let self = self else { return }
            if let action = self.windxEngine.processGift(
                event: ev,
                isSimulated: false,
                isTimerRunning: self.isRunning,
                rules: self.rules,
                catalog: self.allGifts
            ) {
                self.applyTriggerAction(action, allowWhilePaused: false)
            }

            let giftIdNum = ev.giftId > 0 ? ev.giftId : (ev.gift?.id ?? 0)
            let catalogGift = self.allGifts.first(where: { $0.id == giftIdNum })
            let rawName = (ev.gift?.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedName = (catalogGift?.name ?? (rawName.isEmpty ? (ev.gift?.describe ?? "Quà #\(giftIdNum)") : rawName))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let matchedRule = self.findRuleForGiftFeed(giftId: giftIdNum, rawName: rawName, resolvedName: resolvedName)
            let iconUrl = !(matchedRule?.giftIcon.isEmpty ?? true) ? (matchedRule?.giftIcon ?? "") : (catalogGift?.icon ?? "")
            if !iconUrl.isEmpty {
                GiftImageCache.shared.prefetchUrl(iconUrl) { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.updateClockDisplayAndPiP()
                    }
                }
            }

            let uidRaw = ev.user?.displayId.isEmpty == false ? ev.user!.displayId : (ev.user?.id ?? "anon")
            let streakKey = (!ev.groupId.isEmpty && ev.groupId != "0") ? "\(uidRaw)_\(ev.groupId)" : ""
            let badge = matchedRule.map { TimeFormatting.formatCompactRuleDelta($0.deltaSeconds) } ?? ""
            let badgePos = (matchedRule?.deltaSeconds ?? 1) >= 0

            self.appendFeedItem(LiveFeedItem(
                id: UUID(),
                kind: .gift,
                username: self.displayName(from: ev.user),
                text: "",
                giftIcon: iconUrl,
                giftName: resolvedName,
                giftCount: max(1, ev.repeatCount),
                deltaBadge: badge,
                deltaIsPositive: badgePos,
                streakKey: streakKey,
                timestamp: Date().timeIntervalSince1970
            ))
        }

        liveClient.onLike = { [weak self] ev in
            guard let self = self else { return }
            if ev.total > 0 {
                self.tiktokState.totalLikes = max(self.tiktokState.totalLikes, ev.total)
            } else {
                self.tiktokState.totalLikes += max(1, ev.count)
            }
            if let action = self.windxEngine.processLike(
                event: ev,
                isSimulated: false,
                isTimerRunning: self.isRunning,
                config: self.interactions.like
            ) {
                self.applyTriggerAction(action, allowWhilePaused: false)
            } else {
                self.updateClockDisplayAndPiP()
            }
        }

        liveClient.onSocial = { [weak self] ev in
            guard let self = self else { return }
            if let followAction = self.windxEngine.processSocial(
                event: ev,
                isSimulated: false,
                isTimerRunning: self.isRunning,
                followCfg: self.interactions.follow,
                shareCfg: self.interactions.share,
                onShareTriggered: { [weak self] shareAction in
                    self?.applyTriggerAction(shareAction, allowWhilePaused: false)
                }
            ) {
                self.applyTriggerAction(followAction, allowWhilePaused: false)
            }

            let sKey = (ev.common?.displayText?.key ?? "").lowercased()
            let sPat = (ev.common?.displayText?.defaultPattern ?? "").lowercased()
            let uname = self.displayName(from: ev.user)
            let uidKey = (ev.user?.id.isEmpty == false ? ev.user!.id : uname).lowercased()
            let nowMs = Date().timeIntervalSince1970 * 1000.0
            if self.lastFeedSocialTs.count > 200 {
                self.lastFeedSocialTs = self.lastFeedSocialTs.filter { nowMs - $0.value < 5000.0 }
            }

            if sKey.contains("follow") || sPat.contains("follow") || sPat.contains("theo dõi") || ev.followType > 0 || ev.action == 1 {
                let dKey = "f_\(uidKey)"
                if (nowMs - (self.lastFeedSocialTs[dKey] ?? 0)) >= 1500.0 {
                    self.lastFeedSocialTs[dKey] = nowMs
                    self.appendFeedItem(LiveFeedItem(
                        id: UUID(), kind: .follow, username: uname, text: "đã follow chủ phòng",
                        giftIcon: "", giftName: "", giftCount: 0, deltaBadge: "", deltaIsPositive: true,
                        streakKey: "", timestamp: Date().timeIntervalSince1970
                    ))
                }
            } else if sKey.contains("share") || sPat.contains("share") || sPat.contains("chia sẻ") || ev.action == 3 || ev.shareType > 0 {
                let dKey = "s_\(uidKey)"
                if (nowMs - (self.lastFeedSocialTs[dKey] ?? 0)) >= 1500.0 {
                    self.lastFeedSocialTs[dKey] = nowMs
                    self.appendFeedItem(LiveFeedItem(
                        id: UUID(), kind: .share, username: uname, text: "đã chia sẻ phiên LIVE",
                        giftIcon: "", giftName: "", giftCount: 0, deltaBadge: "", deltaIsPositive: true,
                        streakKey: "", timestamp: Date().timeIntervalSince1970
                    ))
                }
            }
        }

        liveClient.onChat = { [weak self] ev in
            guard let self = self else { return }
            let text = ev.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            self.appendFeedItem(LiveFeedItem(
                id: UUID(),
                kind: .chat,
                username: self.displayName(from: ev.user),
                text: text,
                giftIcon: "",
                giftName: "",
                giftCount: 0,
                deltaBadge: "",
                deltaIsPositive: true,
                streakKey: "",
                timestamp: Date().timeIntervalSince1970
            ))
        }

        liveClient.onMember = { [weak self] ev in
            guard let self = self else { return }
            if ev.memberCount > 0 {
                self.tiktokState.viewerCount = ev.memberCount
            }
            self.appendFeedItem(LiveFeedItem(
                id: UUID(),
                kind: .member,
                username: self.displayName(from: ev.user),
                text: "đã vào phòng LIVE",
                giftIcon: "",
                giftName: "",
                giftCount: 0,
                deltaBadge: "",
                deltaIsPositive: true,
                streakKey: "",
                timestamp: Date().timeIntervalSince1970
            ))
        }

        liveClient.onViewerCount = { [weak self] viewers in
            guard let self = self else { return }
            if viewers >= 0 {
                self.tiktokState.viewerCount = viewers
                self.updateClockDisplayAndPiP()
            }
        }

        liveClient.onStreamEnd = { [weak self] reason in
            guard let self = self else { return }
            self.reconnectTask?.cancel()
            self.reconnectTask = nil
            self.pipController.setLiveConnected(false)
            self.handleLiveEndedOrDisconnected(reason: reason)
        }

        liveClient.onDisconnected = { [weak self] reason in
            guard let self = self else { return }
            self.scheduleAutoReconnect(reason: reason)
        }
    }

    // MARK: - Startup & Key Auth
    func startupAuthCheck() async {
        isCheckingAuth = true
        guard let savedKey = keychain.savedKey else {
            isCheckingAuth = false
            isAuthenticated = false
            return
        }

        activeKey = savedKey
        loadWorkspaceForKey(savedKey)

        do {
            try await keyAuth.verify(key: savedKey, deviceId: deviceId)
            enterAuthenticatedApp()
        } catch let err as KeyAuthError {
            switch err {
            case .message(let msg):
                invalidateCurrentKey(message: msg)
                isCheckingAuth = false
            case .network(let msg):
                // Mạng tạm gián đoạn nhưng key hợp lệ đã lưu cục bộ -> giữ giao diện hoạt động
                enterAuthenticatedApp()
                showToast(msg)
            }
        } catch {
            enterAuthenticatedApp()
        }
    }

    func activateKey() async {
        let raw = keyInput.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !raw.isEmpty else {
            keyError = "Vui lòng nhập Key kích hoạt."
            return
        }
        keyError = ""
        isCheckingAuth = true

        do {
            let finalKey = try await keyAuth.activate(key: raw, deviceId: deviceId)
            keychain.savedKey = finalKey
            activeKey = finalKey
            loadWorkspaceForKey(finalKey)
            enterAuthenticatedApp()
            showToast("Đã kích hoạt Key thành công")
        } catch {
            keyError = error.localizedDescription
            isCheckingAuth = false
        }
    }

    func switchToAnotherKey() {
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectAttempt = 0
        pipController.setLiveConnected(false)
        liveClient.disconnect(reason: nil)
        windxEngine.resetSession(connectedAtMs: 0)
        tiktokState = .empty
        liveFeed.removeAll()
        liveFeedVersion += 1
        cachedGiftBadges = []
        tickTimer?.invalidate()
        tickTimer = nil
        fifoPlayer.clearQueue()
        saveLocalSnapshot()

        keychain.savedKey = nil
        activeKey = ""
        keyInput = ""
        keyError = ""
        isAuthenticated = false
        isBooted = false
    }

    private func invalidateCurrentKey(message: String) {
        switchToAnotherKey()
        keyError = message
    }

    private func enterAuthenticatedApp() {
        isAuthenticated = true
        isCheckingAuth = false
        if !isBooted {
            isBooted = true
            startLocalClockLoop()
        }
        if allGifts.isEmpty {
            Task { await loadGifts(forceRefresh: false) }
        }
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .inactive, .background:
            if isAuthenticated && !activeKey.isEmpty {
                saveLocalSnapshot()
            }
        case .active:
            if isAuthenticated {
                updateClockDisplayAndPiP()
            }
        @unknown default:
            break
        }
    }

    // MARK: - Per-Key Workspace Persistence
    private func loadWorkspaceForKey(_ key: String) {
        if let backup = store.load(forKey: key) {
            usernameInput = backup.username
            tiktokState = TikTokState(status: "disconnected", username: backup.username, roomId: "", viewerCount: 0, totalLikes: 0, error: "")
            defaultSeconds = max(1, backup.defaultSeconds)
            allowNegative = backup.allowNegative
            rules = backup.rules
            interactions = backup.interactions
            customSounds = backup.customSounds ?? []
            sounds = store.builtInSounds() + customSounds
            if let cached = backup.cachedGifts, !cached.isEmpty {
                allGifts = cached
            }

            var rem = backup.remainingMs
            if backup.running {
                rem -= max(0, Date().timeIntervalSince1970 * 1000.0 - backup.syncedAt)
                if !backup.allowNegative && rem <= 0 {
                    rem = floorMs - ((-rem).truncatingRemainder(dividingBy: floorMs))
                }
            } else if !backup.allowNegative && rem < 0 {
                rem = 0
            }
            baseRemainingMs = rem
            baseSyncedAt = Date().timeIntervalSince1970
            isRunning = backup.running
            activeEffect = backup.lastEffect
        } else {
            usernameInput = ""
            tiktokState = .empty
            defaultSeconds = 3600
            allowNegative = false
            rules = []
            interactions = .default
            customSounds = []
            sounds = store.builtInSounds()
            baseRemainingMs = 3_600_000
            baseSyncedAt = Date().timeIntervalSince1970
            isRunning = false
            activeEffect = nil
            saveLocalSnapshot()
        }
        syncGiftBadgesToPiP()
    }

    func syncGiftBadgesToPiP() {
        cachedGiftBadges = rules.map { rule in
            let matched = allGifts.first(where: { $0.id == rule.giftId })
            var urls = matched?.iconUrls ?? []
            if !rule.giftIcon.isEmpty && !urls.contains(rule.giftIcon) {
                urls.insert(rule.giftIcon, at: 0)
            }
            return PiPGiftBadge(
                giftId: rule.giftId,
                iconUrl: rule.giftIcon.isEmpty ? (matched?.icon ?? "") : rule.giftIcon,
                fallbackUrls: urls,
                deltaText: TimeFormatting.formatCompactRuleDelta(rule.deltaSeconds),
                isPositive: rule.deltaSeconds >= 0
            )
        }
        GiftImageCache.shared.prefetch(badges: cachedGiftBadges) { [weak self] in
            Task { @MainActor [weak self] in
                self?.updateClockDisplayAndPiP()
            }
        }
        updateClockDisplayAndPiP()
    }

    func saveLocalSnapshot() {
        guard !activeKey.isEmpty else { return }
        let snap = LocalWorkspaceBackup(
            key: activeKey,
            savedAt: Date().timeIntervalSince1970 * 1000.0,
            username: tiktokState.username.isEmpty ? usernameInput : tiktokState.username,
            defaultSeconds: defaultSeconds,
            allowNegative: allowNegative,
            rules: rules,
            interactions: interactions,
            remainingMs: currentRemainingMs(),
            running: isRunning,
            syncedAt: Date().timeIntervalSince1970 * 1000.0,
            lastEffect: activeEffect,
            customSounds: customSounds,
            cachedGifts: allGifts.isEmpty ? nil : allGifts
        )
        store.save(snap, forKey: activeKey)
    }

    // MARK: - Clock Logic (60s Floor & Bounce/Shake Effects)
    private func startLocalClockLoop() {
        tickTimer?.invalidate()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateClockDisplayAndPiP()
            }
        }
    }

    private func currentRemainingMs() -> Double {
        var rem = baseRemainingMs
        if isRunning {
            rem -= max(0, (Date().timeIntervalSince1970 - baseSyncedAt) * 1000.0)
            if !allowNegative && rem <= 0 {
                rem = floorMs - ((-rem).truncatingRemainder(dividingBy: floorMs))
            }
        } else if !allowNegative && rem < 0 {
            rem = 0
        }
        return rem
    }

    private func commitClockSnapshot() {
        let nowVal = currentRemainingMs()
        baseRemainingMs = nowVal
        baseSyncedAt = Date().timeIntervalSince1970
    }

    private func updateClockDisplayAndPiP() {
        let now = Date().timeIntervalSince1970

        if isRunning && !allowNegative {
            let raw = baseRemainingMs - max(0, (now - baseSyncedAt) * 1000.0)
            if raw <= 0 {
                baseRemainingMs = floorMs - ((-raw).truncatingRemainder(dividingBy: floorMs))
                baseSyncedAt = now
                triggerVisualEffect(kind: "floor60", deltaText: "↺ 00:01:00", label: "Tự quay lại 60s")
                saveLocalSnapshot()
            }
        }

        if activeEffect != nil && (now - lastActiveEffectTimestamp) >= 1.25 {
            activeEffect = nil
        }

        clockText = TimeFormatting.formatMs(currentRemainingMs())

        let snap = ClockRenderSnapshot(
            remainingMs: baseRemainingMs,
            running: isRunning,
            syncedAt: baseSyncedAt,
            allowNegative: allowNegative,
            lastEffectKind: activeEffect?.kind ?? "",
            lastEffectDeltaText: activeEffect?.deltaText ?? "",
            lastEffectAt: lastActiveEffectTimestamp,
            floorMs: floorMs,
            giftBadges: cachedGiftBadges,
            isLiveConnected: tiktokState.status == "connected",
            liveUsername: tiktokState.username.isEmpty ? usernameInput : tiktokState.username,
            viewerCount: tiktokState.viewerCount,
            totalLikes: tiktokState.totalLikes,
            recentFeed: Array(liveFeed.suffix(12))
        )
        pipController.updateSnapshot(snap)
    }

    private func triggerVisualEffect(kind: String, deltaText: String, label: String) {
        let nowMs = Date().timeIntervalSince1970 * 1000.0
        activeEffect = TimerEffect(kind: kind, deltaText: deltaText, at: nowMs, label: label)
        lastActiveEffectTimestamp = Date().timeIntervalSince1970
        effectSequence += 1
    }

    private func applyTriggerAction(_ action: WindXEventEngine.TriggerAction, allowWhilePaused: Bool) {
        if !allowWhilePaused && !isRunning {
            return
        }
        commitClockSnapshot()
        guard action.deltaSeconds != 0 else { return }

        var kind = action.deltaSeconds > 0 ? "plus" : "minus"
        var deltaText = TimeFormatting.formatSignedSeconds(action.deltaSeconds)

        if action.deltaSeconds < 0 && !allowNegative {
            let nextMs = baseRemainingMs + Double(action.deltaSeconds) * 1000.0
            if baseRemainingMs <= floorMs || nextMs < floorMs {
                baseRemainingMs = floorMs
                kind = "floor60"
                deltaText = "↺ 00:01:00"
            } else {
                baseRemainingMs = nextMs
            }
        } else {
            baseRemainingMs += Double(action.deltaSeconds) * 1000.0
        }

        baseSyncedAt = Date().timeIntervalSince1970
        triggerVisualEffect(kind: kind, deltaText: deltaText, label: action.kindLabel)

        if !action.soundId.isEmpty && action.repeatTimes > 0,
           let url = store.resolveSoundURL(soundId: action.soundId, customSounds: customSounds, forKey: activeKey) {
            fifoPlayer.enqueue(url: url, count: action.repeatTimes)
        }

        updateClockDisplayAndPiP()
        saveLocalSnapshot()
    }

    // MARK: - User Actions
    func toggleTimer() {
        setTimerRunning(!isRunning)
    }

    func setTimerRunning(_ running: Bool) {
        if running {
            if !isRunning {
                baseSyncedAt = Date().timeIntervalSince1970
                isRunning = true
            }
        } else {
            commitClockSnapshot()
            isRunning = false
        }
        updateClockDisplayAndPiP()
        saveLocalSnapshot()
    }

    func resetTimer() {
        baseRemainingMs = defaultSeconds * 1000.0
        baseSyncedAt = Date().timeIntervalSince1970
        isRunning = false
        activeEffect = nil
        fifoPlayer.clearQueue()
        updateClockDisplayAndPiP()
        saveLocalSnapshot()
        showToast("Đã đặt lại đồng hồ")
    }

    func setTimer(seconds: Int, saveDefault: Bool) {
        let clamped = allowNegative ? seconds : max(1, seconds)
        baseRemainingMs = Double(clamped) * 1000.0
        baseSyncedAt = Date().timeIntervalSince1970
        if saveDefault {
            defaultSeconds = Double(max(1, clamped))
        }
        updateClockDisplayAndPiP()
        saveLocalSnapshot()
        showToast("Đã đặt giờ mới")
    }

    func connectTikTok() async {
        let cleaned = usernameInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^@+", with: "", options: .regularExpression)
        guard !cleaned.isEmpty else {
            showToast("Hãy nhập ID TikTok trước")
            return
        }
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectAttempt = 0
        lastFeedSocialTs.removeAll()
        liveFeed.removeAll()
        liveFeedVersion += 1

        usernameInput = cleaned
        isConnectingTikTok = true
        tiktokState = TikTokState(status: "connecting", username: cleaned, roomId: "", viewerCount: 0, totalLikes: 0, error: "")
        saveLocalSnapshot()

        do {
            let res = try await liveClient.connect(rawUsername: cleaned)
            windxEngine.resetSession(connectedAtMs: Date().timeIntervalSince1970 * 1000.0)
            tiktokState = TikTokState(status: "connected", username: cleaned, roomId: res.roomId, viewerCount: res.initialViewers, totalLikes: 0, error: "")
            pipController.setLiveConnected(true)
            isConnectingTikTok = false
            updateClockDisplayAndPiP()
            saveLocalSnapshot()
            showToast("Đã kết nối @\(cleaned)")
        } catch {
            pipController.setLiveConnected(false)
            tiktokState = TikTokState(status: "error", username: cleaned, roomId: "", viewerCount: 0, totalLikes: 0, error: error.localizedDescription)
            isConnectingTikTok = false
            updateClockDisplayAndPiP()
            saveLocalSnapshot()
            showToast(error.localizedDescription)
        }
    }

    func disconnectTikTok() {
        reconnectTask?.cancel()
        reconnectTask = nil
        reconnectAttempt = 0
        pipController.setLiveConnected(false)
        liveClient.disconnect(reason: nil)
        windxEngine.resetSession(connectedAtMs: 0)
        tiktokState = TikTokState(status: "disconnected", username: usernameInput, roomId: "", viewerCount: 0, totalLikes: tiktokState.totalLikes, error: "")
        updateClockDisplayAndPiP()
        saveLocalSnapshot()
    }

    private func scheduleAutoReconnect(reason: String) {
        let targetUser = (tiktokState.username.isEmpty ? usernameInput : tiktokState.username)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetUser.isEmpty else {
            pipController.setLiveConnected(false)
            handleLiveEndedOrDisconnected(reason: reason)
            return
        }

        reconnectTask?.cancel()
        let delays: [UInt64] = [2, 4, 6, 10]
        reconnectTask = Task { [weak self] in
            guard let self = self else { return }
            var lastReason = reason
            for (idx, delaySec) in delays.enumerated() {
                if Task.isCancelled { return }
                let attempt = idx + 1
                self.reconnectAttempt = attempt
                self.tiktokState.status = "connecting"
                self.tiktokState.error = "Mất kết nối, đang tự kết nối lại (\(attempt)/\(delays.count))..."
                self.updateClockDisplayAndPiP()
                try? await Task.sleep(nanoseconds: delaySec * 1_000_000_000)
                if Task.isCancelled { return }

                do {
                    let res = try await self.liveClient.connect(rawUsername: targetUser)
                    if Task.isCancelled { return }
                    self.windxEngine.resetSession(connectedAtMs: Date().timeIntervalSince1970 * 1000.0)
                    self.reconnectAttempt = 0
                    self.tiktokState = TikTokState(
                        status: "connected",
                        username: targetUser,
                        roomId: res.roomId,
                        viewerCount: max(self.tiktokState.viewerCount, res.initialViewers),
                        totalLikes: self.tiktokState.totalLikes,
                        error: ""
                    )
                    self.pipController.setLiveConnected(true)
                    self.updateClockDisplayAndPiP()
                    self.saveLocalSnapshot()
                    self.showToast("Đã tự kết nối lại @\(targetUser)")
                    return
                } catch {
                    lastReason = error.localizedDescription
                }
            }
            if !Task.isCancelled {
                self.reconnectAttempt = 0
                self.pipController.setLiveConnected(false)
                self.handleLiveEndedOrDisconnected(reason: lastReason)
                self.showToast(lastReason)
            }
        }
    }

    private func handleLiveEndedOrDisconnected(reason: String) {
        windxEngine.resetSession(connectedAtMs: 0)
        tiktokState.status = "error"
        tiktokState.roomId = ""
        tiktokState.viewerCount = 0
        tiktokState.error = reason
        isConnectingTikTok = false
        updateClockDisplayAndPiP()
        saveLocalSnapshot()
    }

    func loadGifts(forceRefresh: Bool) async {
        if !forceRefresh && !allGifts.isEmpty {
            syncGiftBadgesToPiP()
            return
        }
        isLoadingGifts = true
        giftsError = ""
        defer { isLoadingGifts = false }

        do {
            let list = try await liveClient.fetchAvailableGifts()
            allGifts = list
            syncGiftBadgesToPiP()
            saveLocalSnapshot()
            if forceRefresh {
                showToast("Đã tải \(list.count) quà tặng TikTok")
            }
        } catch {
            giftsError = error.localizedDescription
        }
    }

    func previewSound(soundId: String) {
        guard !soundId.isEmpty,
              let url = store.resolveSoundURL(soundId: soundId, customSounds: customSounds, forKey: activeKey) else {
            showToast("Chưa chọn âm thanh")
            return
        }
        fifoPlayer.enqueue(url: url, count: 1)
    }

    func importAudioFile(fileName: String, data: Data) -> SoundItem? {
        guard !data.isEmpty else {
            showToast("File âm thanh rỗng hoặc chưa tải về máy")
            return nil
        }
        if data.count > 10 * 1024 * 1024 {
            showToast("File âm thanh tối đa 10 MB")
            return nil
        }
        guard let item = store.importCustomSound(originalName: fileName, data: data, forKey: activeKey),
              let savedURL = store.resolveSoundURL(soundId: item.id, customSounds: [item], forKey: activeKey) else {
            showToast("Không lưu được file âm thanh này")
            return nil
        }
        if (try? AVAudioPlayer(contentsOf: savedURL)) == nil && (try? AVAudioPlayer(data: data)) == nil {
            try? FileManager.default.removeItem(at: savedURL)
            showToast("iOS không đọc được file '\(fileName)' (hãy thử MP3/M4A/WAV)")
            return nil
        }
        customSounds.append(item)
        sounds = store.builtInSounds() + customSounds
        saveLocalSnapshot()
        showToast("Đã thêm âm thanh: \(item.name)")
        return item
    }

    func saveGiftRule(_ rule: GiftRule) {
        if let idx = rules.firstIndex(where: { $0.giftId == rule.giftId }) {
            rules[idx] = rule
        } else {
            rules.append(rule)
        }
        syncGiftBadgesToPiP()
        saveLocalSnapshot()
        showToast("Đã lưu: \(rule.giftName)")
    }

    func deleteGiftRule(giftId: Int) {
        rules.removeAll { $0.giftId == giftId }
        syncGiftBadgesToPiP()
        saveLocalSnapshot()
    }

    func saveLikeConfig(_ cfg: LikeConfig) {
        interactions.like = cfg
        saveLocalSnapshot()
        showToast("Đã lưu cài đặt Tap Tim")
    }

    func saveFollowConfig(_ cfg: FollowConfig) {
        interactions.follow = cfg
        saveLocalSnapshot()
        showToast("Đã lưu cài đặt Follow")
    }

    func saveShareConfig(_ cfg: ShareConfig) {
        interactions.share = cfg
        saveLocalSnapshot()
        showToast("Đã lưu cài đặt Share")
    }

    // MARK: - Local Event Simulators (Test nút)
    func sendTestGift(rule: GiftRule) {
        var meta = ProtoGiftMeta()
        meta.id = rule.giftId
        meta.name = rule.giftName
        meta.diamondCount = rule.diamondCount
        var ev = ProtoGiftEvent()
        ev.giftId = rule.giftId
        ev.repeatCount = 1
        ev.gift = meta
        ev.user = ProtoUser(id: "test_user", nickname: "TestUser", displayId: "test_user", secUid: "")

        appendFeedItem(LiveFeedItem(
            id: UUID(),
            kind: .gift,
            username: "TestUser",
            text: "",
            giftIcon: rule.giftIcon,
            giftName: rule.giftName,
            giftCount: 1,
            deltaBadge: TimeFormatting.formatCompactRuleDelta(rule.deltaSeconds),
            deltaIsPositive: rule.deltaSeconds >= 0,
            streakKey: "",
            timestamp: Date().timeIntervalSince1970
        ))

        if let action = windxEngine.processGift(event: ev, isSimulated: true, isTimerRunning: isRunning, rules: rules, catalog: allGifts) {
            applyTriggerAction(action, allowWhilePaused: true)
        }
    }

    func sendTestLike() {
        tiktokState.totalLikes += 12
        updateClockDisplayAndPiP()
        var ev = ProtoLikeEvent()
        ev.count = 12
        ev.user = ProtoUser(id: "test_liker", nickname: "TestLiker", displayId: "test_liker", secUid: "")
        if let action = windxEngine.processLike(event: ev, isSimulated: true, isTimerRunning: isRunning, config: interactions.like) {
            applyTriggerAction(action, allowWhilePaused: true)
            showToast("Đã test 12 Tap Tim")
        } else {
            showToast("Đã tích lũy 12 Tap Tim (chưa đủ mốc)")
        }
    }

    func sendTestFollow() {
        let testUser = ProtoUser(id: "test_follower_\(Int.random(in: 100...999))", nickname: "Khách Test", displayId: "test_follower_\(Int.random(in: 100...999))", secUid: "")
        appendFeedItem(LiveFeedItem(
            id: UUID(), kind: .follow, username: "Khách Test", text: "đã follow chủ phòng",
            giftIcon: "", giftName: "", giftCount: 0, deltaBadge: "", deltaIsPositive: true,
            streakKey: "", timestamp: Date().timeIntervalSince1970
        ))
        if let action = windxEngine.processFollow(user: testUser, common: nil, isSimulated: true, isTimerRunning: isRunning, config: interactions.follow) {
            applyTriggerAction(action, allowWhilePaused: true)
            showToast("Đã test Follow")
        }
    }

    func sendTestShare() {
        let testUser = ProtoUser(id: "test_sharer_\(Int.random(in: 100...999))", nickname: "Khách Share", displayId: "test_sharer_\(Int.random(in: 100...999))", secUid: "")
        appendFeedItem(LiveFeedItem(
            id: UUID(), kind: .share, username: "Khách Share", text: "đã chia sẻ phiên LIVE",
            giftIcon: "", giftName: "", giftCount: 0, deltaBadge: "", deltaIsPositive: true,
            streakKey: "", timestamp: Date().timeIntervalSince1970
        ))
        windxEngine.scheduleShare(user: testUser, common: nil, isSimulated: true, isTimerRunning: isRunning, config: interactions.share) { [weak self] action in
            self?.applyTriggerAction(action, allowWhilePaused: true)
        }
        showToast("Đã test Share")
    }

    func showToast(_ msg: String) {
        toastTask?.cancel()
        toastMessage = msg
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_300_000_000)
            if !Task.isCancelled {
                toastMessage = nil
            }
        }
    }
}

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
    private var isBooted = false

    init() {
        self.deviceId = keychain.getOrCreateDeviceId()
        self.sounds = store.builtInSounds()

        setupCallbacks()

        Task {
            await startupAuthCheck()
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
        }

        liveClient.onLike = { [weak self] ev in
            guard let self = self else { return }
            if let action = self.windxEngine.processLike(
                event: ev,
                isSimulated: false,
                isTimerRunning: self.isRunning,
                config: self.interactions.like
            ) {
                self.applyTriggerAction(action, allowWhilePaused: false)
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
        }

        liveClient.onViewerCount = { [weak self] viewers in
            guard let self = self else { return }
            self.tiktokState.viewerCount = viewers
        }

        liveClient.onStreamEnd = { [weak self] reason in
            guard let self = self else { return }
            self.handleLiveEndedOrDisconnected(reason: reason)
        }

        liveClient.onDisconnected = { [weak self] reason in
            guard let self = self else { return }
            self.handleLiveEndedOrDisconnected(reason: reason)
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
        liveClient.disconnect(reason: nil)
        windxEngine.resetSession(connectedAtMs: 0)
        tiktokState = .empty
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
            tiktokState = TikTokState(status: "disconnected", username: backup.username, roomId: "", viewerCount: 0, error: "")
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
            lastEffectAt: lastActiveEffectTimestamp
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
        usernameInput = cleaned
        isConnectingTikTok = true
        tiktokState = TikTokState(status: "connecting", username: cleaned, roomId: "", viewerCount: 0, error: "")
        saveLocalSnapshot()

        do {
            let roomId = try await liveClient.connect(rawUsername: cleaned)
            windxEngine.resetSession(connectedAtMs: Date().timeIntervalSince1970 * 1000.0)
            tiktokState = TikTokState(status: "connected", username: cleaned, roomId: roomId, viewerCount: 0, error: "")
            isConnectingTikTok = false
            saveLocalSnapshot()
            showToast("Đã kết nối @\(cleaned)")
        } catch {
            tiktokState = TikTokState(status: "error", username: cleaned, roomId: "", viewerCount: 0, error: error.localizedDescription)
            isConnectingTikTok = false
            saveLocalSnapshot()
            showToast(error.localizedDescription)
        }
    }

    func disconnectTikTok() {
        liveClient.disconnect(reason: nil)
        windxEngine.resetSession(connectedAtMs: 0)
        tiktokState = TikTokState(status: "disconnected", username: usernameInput, roomId: "", viewerCount: 0, error: "")
        saveLocalSnapshot()
    }

    private func handleLiveEndedOrDisconnected(reason: String) {
        windxEngine.resetSession(connectedAtMs: 0)
        tiktokState.status = "error"
        tiktokState.roomId = ""
        tiktokState.viewerCount = 0
        tiktokState.error = reason
        isConnectingTikTok = false
        saveLocalSnapshot()
    }

    func loadGifts(forceRefresh: Bool) async {
        if !forceRefresh && !allGifts.isEmpty {
            return
        }
        isLoadingGifts = true
        giftsError = ""
        defer { isLoadingGifts = false }

        do {
            let list = try await liveClient.fetchAvailableGifts()
            allGifts = list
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
        if data.count > 10 * 1024 * 1024 {
            showToast("File âm thanh tối đa 10 MB")
            return nil
        }
        guard let item = store.importCustomSound(originalName: fileName, data: data, forKey: activeKey) else {
            showToast("Không lưu được file âm thanh này")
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
        saveLocalSnapshot()
        showToast("Đã lưu: \(rule.giftName)")
    }

    func deleteGiftRule(giftId: Int) {
        rules.removeAll { $0.giftId == giftId }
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
        ev.user = ProtoUser(id: "test_user", nickname: "Test", displayId: "test_user", secUid: "")

        if let action = windxEngine.processGift(event: ev, isSimulated: true, isTimerRunning: isRunning, rules: rules, catalog: allGifts) {
            applyTriggerAction(action, allowWhilePaused: true)
        }
    }

    func sendTestLike() {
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
        let testUser = ProtoUser(id: "test_follower_\(Int.random(in: 100...999))", nickname: "Test", displayId: "test_follower_\(Int.random(in: 100...999))", secUid: "")
        if let action = windxEngine.processFollow(user: testUser, common: nil, isSimulated: true, isTimerRunning: isRunning, config: interactions.follow) {
            applyTriggerAction(action, allowWhilePaused: true)
            showToast("Đã test Follow")
        }
    }

    func sendTestShare() {
        let testUser = ProtoUser(id: "test_sharer_\(Int.random(in: 100...999))", nickname: "Test", displayId: "test_sharer_\(Int.random(in: 100...999))", secUid: "")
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

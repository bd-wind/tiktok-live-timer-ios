import Foundation
import SwiftUI
import AVFoundation

@MainActor
final class AppViewModel: ObservableObject {
    // Auth & Server
    @Published var isAuthenticated = false
    @Published var isCheckingAuth = true
    @Published var activeKey = ""
    @Published var keyInput = ""
    @Published var keyError = ""
    @Published var serverURL: String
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
    @Published var tiktokState = TikTokState(status: "disconnected", username: "", roomId: "", viewerCount: 0, error: "")
    @Published var isConnectingTikTok = false

    // Rules, Gifts, Sounds, Interactions
    @Published var rules: [GiftRule] = []
    @Published var allGifts: [GiftItem] = []
    @Published var isLoadingGifts = false
    @Published var giftsError = ""
    @Published var sounds: [SoundItem] = []
    @Published var interactions = InteractionsConfig.default

    // Status & Toast
    @Published var toastMessage: String?
    @Published var isSSEConnected = false

    let pipController = PiPClockController()
    private let sseClient = SSEClient()
    private let fifoPlayer = FIFOAudioPlayer.shared
    private let keychain = KeychainService.shared
    private let store = LocalWorkspaceStore.shared

    private var baseRemainingMs: Double = 3_600_000
    private var baseSyncedAt: TimeInterval = Date().timeIntervalSince1970
    private var lastEffectAtMs: Double = 0
    private var lastActiveEffectTimestamp: TimeInterval = 0
    private var tickTimer: Timer?
    private var toastTask: Task<Void, Never>?
    private var initialSyncDone = false
    private var isBooted = false

    init() {
        self.deviceId = keychain.getOrCreateDeviceId()
        self.serverURL = keychain.savedServerURL

        setupCallbacks()

        Task {
            await startupAuthCheck()
        }
    }

    private func setupCallbacks() {
        pipController.onToggleRunningRequested = { [weak self] wantRunning in
            guard let self = self else { return }
            Task {
                await self.setTimerRunning(wantRunning)
            }
        }

        sseClient.onConnectionState = { [weak self] connected in
            self?.isSSEConnected = connected
        }

        sseClient.onAuthFailure = { [weak self] msg in
            guard let self = self else { return }
            self.handleAuthInvalidated(message: msg)
        }

        sseClient.onEvent = { [weak self] eventName, data in
            guard let self = self else { return }
            self.handleSSEEvent(name: eventName, data: data)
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
        restoreLocalSnapshotIfPresent(forKey: savedKey)

        do {
            _ = try await APIClient.shared.verifyKey(baseURL: serverURL, key: savedKey, deviceId: deviceId)
            isAuthenticated = true
            isCheckingAuth = false
            await bootAuthenticatedSession()
        } catch let err as APIError {
            switch err {
            case .authError(let msg):
                handleAuthInvalidated(message: msg)
                isCheckingAuth = false
            case .networkError(let msg), .serverError(let msg):
                // Giữ giao diện & trạng thái riêng của Key đã lưu cục bộ khi mạng tạm gián đoạn
                isAuthenticated = true
                isCheckingAuth = false
                showToast(msg)
                await bootAuthenticatedSession()
            }
        } catch {
            isAuthenticated = true
            isCheckingAuth = false
            await bootAuthenticatedSession()
        }
    }

    func activateKey() async {
        let cleaned = keyInput.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !cleaned.isEmpty else {
            keyError = "Vui lòng nhập Key kích hoạt."
            return
        }
        keychain.savedServerURL = serverURL
        keyError = ""
        isCheckingAuth = true

        do {
            let res = try await APIClient.shared.activateKey(baseURL: serverURL, key: cleaned, deviceId: deviceId)
            let finalKey = (res.key ?? cleaned).uppercased()
            keychain.savedKey = finalKey
            activeKey = finalKey
            restoreLocalSnapshotIfPresent(forKey: finalKey)
            isAuthenticated = true
            isCheckingAuth = false
            await bootAuthenticatedSession()
            showToast("Đã kích hoạt Key thành công")
        } catch {
            keyError = error.localizedDescription
            isCheckingAuth = false
        }
    }

    func updateServerURL(_ rawURL: String) async {
        let normalized = keychain.normalizeServerURL(rawURL)
        keychain.savedServerURL = normalized
        serverURL = normalized
        showToast("Đã lưu Server: \(normalized)")
        if isAuthenticated {
            sseClient.start(baseURL: serverURL, key: activeKey, deviceId: deviceId)
            await refreshStateSilently()
            await loadSounds(preloadFiles: true)
            await loadGifts(forceRefresh: false)
        }
    }

    private func handleAuthInvalidated(message: String) {
        sseClient.stop()
        tickTimer?.invalidate()
        tickTimer = nil
        fifoPlayer.clearQueue()
        keychain.savedKey = nil
        activeKey = ""
        isAuthenticated = false
        isBooted = false
        initialSyncDone = false
        keyError = message
    }

    private func bootAuthenticatedSession() async {
        guard !activeKey.isEmpty else { return }
        if !isBooted {
            isBooted = true
            startLocalClockLoop()
        }

        sseClient.start(baseURL: serverURL, key: activeKey, deviceId: deviceId)
        await refreshStateWithBackupSync()
        await loadSounds(preloadFiles: true)
        await loadGifts(forceRefresh: false)
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        switch phase {
        case .active:
            if isAuthenticated && !activeKey.isEmpty {
                sseClient.reconnectIfNeeded()
                Task {
                    await refreshStateSilently()
                }
            }
        case .inactive, .background:
            if isAuthenticated && !activeKey.isEmpty {
                saveLocalSnapshot()
            }
        @unknown default:
            break
        }
    }

    // MARK: - Persistence Per Key
    private func restoreLocalSnapshotIfPresent(forKey key: String) {
        guard let backup = store.load(forKey: key) else { return }
        usernameInput = backup.username
        defaultSeconds = backup.defaultSeconds
        allowNegative = backup.allowNegative
        rules = backup.rules
        interactions = backup.interactions
        if let savedSounds = backup.sounds, !savedSounds.isEmpty {
            sounds = savedSounds
        }

        var rem = backup.remainingMs
        if backup.running {
            rem -= max(0, Date().timeIntervalSince1970 * 1000.0 - backup.syncedAt)
            if !backup.allowNegative && rem <= 0 {
                rem = 60_000 - ((-rem).truncatingRemainder(dividingBy: 60_000))
            }
        } else if !backup.allowNegative && rem < 0 {
            rem = 0
        }
        baseRemainingMs = rem
        baseSyncedAt = Date().timeIntervalSince1970
        isRunning = backup.running
        updateClockDisplayAndPiP()
    }

    func saveLocalSnapshot() {
        guard isAuthenticated, !activeKey.isEmpty else { return }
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
            sounds: sounds
        )
        store.save(snap, forKey: activeKey)
    }

    private func refreshStateWithBackupSync() async {
        do {
            var st = try await APIClient.shared.fetchState(baseURL: serverURL, key: activeKey, deviceId: deviceId)
            if !initialSyncDone {
                initialSyncDone = true
                let serverLooksEmpty = st.rules.isEmpty && st.tiktok.username.isEmpty && st.timer.defaultSeconds == 3600
                if serverLooksEmpty, let backup = store.load(forKey: activeKey) {
                    let backupHasData = !backup.rules.isEmpty || !backup.username.isEmpty || backup.defaultSeconds != 3600 || backup.interactions != .default
                    if backupHasData {
                        if let synced = try? await APIClient.shared.syncWorkspace(baseURL: serverURL, key: activeKey, deviceId: deviceId, backup: backup) {
                            st = synced
                        }
                    }
                }
            }
            applyWorkspaceState(st)
        } catch let err as APIError {
            if case .authError(let msg) = err {
                handleAuthInvalidated(message: msg)
            }
        } catch {}
    }

    func refreshStateSilently() async {
        guard isAuthenticated, !activeKey.isEmpty else { return }
        do {
            let st = try await APIClient.shared.fetchState(baseURL: serverURL, key: activeKey, deviceId: deviceId)
            applyWorkspaceState(st)
        } catch let err as APIError {
            if case .authError(let msg) = err {
                handleAuthInvalidated(message: msg)
            }
        } catch {}
    }

    private func applyWorkspaceState(_ st: WorkspaceState) {
        baseRemainingMs = st.timer.remainingMs
        baseSyncedAt = Date().timeIntervalSince1970
        isRunning = st.timer.running
        allowNegative = st.timer.allowNegative
        defaultSeconds = st.timer.defaultSeconds
        tiktokState = st.tiktok
        if !st.tiktok.username.isEmpty && usernameInput.isEmpty {
            usernameInput = st.tiktok.username
        }
        rules = st.rules
        interactions = st.interactions

        if let eff = st.timer.lastEffect, eff.at > lastEffectAtMs {
            lastEffectAtMs = eff.at
            activeEffect = eff
            lastActiveEffectTimestamp = Date().timeIntervalSince1970
            effectSequence += 1
        }

        updateClockDisplayAndPiP()
        saveLocalSnapshot()
    }

    // MARK: - Clock Loop & PiP Sync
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
                rem = 60_000 - ((-rem).truncatingRemainder(dividingBy: 60_000))
            }
        } else if !allowNegative && rem < 0 {
            rem = 0
        }
        return rem
    }

    private func updateClockDisplayAndPiP() {
        let now = Date().timeIntervalSince1970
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

    // MARK: - SSE Handler
    private func handleSSEEvent(name: String, data: Data) {
        let decoder = JSONDecoder()
        if name == "state" {
            if let st = try? decoder.decode(WorkspaceState.self, from: data) {
                applyWorkspaceState(st)
            }
        } else if name == "audio_enqueue" {
            if let payload = try? decoder.decode(AudioEnqueuePayload.self, from: data) {
                Task {
                    await playSoundPayload(payload)
                }
            }
        } else if name == "audio_clear" || name == "tiktok_session_reset" {
            fifoPlayer.clearQueue()
        }
    }

    private func playSoundPayload(_ payload: AudioEnqueuePayload) async {
        let soundId = payload.soundId ?? URL(string: payload.url)?.lastPathComponent ?? ""
        guard !soundId.isEmpty, let url = await ensureSoundCached(soundId: soundId, urlPath: payload.url) else {
            return
        }
        fifoPlayer.enqueue(url: url, count: payload.count)
    }

    private func ensureSoundCached(soundId: String, urlPath: String) async -> URL? {
        guard !activeKey.isEmpty else { return nil }
        let localURL = store.cachedSoundURL(soundId: soundId, forKey: activeKey)
        if FileManager.default.fileExists(atPath: localURL.path) {
            return localURL
        }
        let targetPath = urlPath.isEmpty ? "/api/sounds/file/\(soundId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? soundId)" : urlPath
        guard let data = try? await APIClient.shared.downloadData(baseURL: serverURL, pathOrURL: targetPath, key: activeKey, deviceId: deviceId) else {
            return nil
        }
        return store.saveSoundData(data, soundId: soundId, forKey: activeKey)
    }

    // MARK: - User Actions
    func toggleTimer() async {
        await setTimerRunning(!isRunning)
    }

    func setTimerRunning(_ running: Bool) async {
        let action = running ? "start" : "pause"
        do {
            let st = try await APIClient.shared.timerControl(baseURL: serverURL, key: activeKey, deviceId: deviceId, action: action)
            applyWorkspaceState(st)
        } catch {
            showToast(error.localizedDescription)
        }
    }

    func resetTimer() async {
        do {
            let st = try await APIClient.shared.timerControl(baseURL: serverURL, key: activeKey, deviceId: deviceId, action: "reset")
            applyWorkspaceState(st)
            showToast("Đã đặt lại đồng hồ")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    func setTimer(seconds: Int, saveDefault: Bool) async {
        do {
            let st = try await APIClient.shared.timerControl(baseURL: serverURL, key: activeKey, deviceId: deviceId, action: "set", seconds: max(1, seconds), saveDefault: saveDefault)
            applyWorkspaceState(st)
            showToast("Đã đặt giờ mới")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    func connectTikTok() async {
        let cleaned = usernameInput.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "^@+", with: "", options: .regularExpression)
        guard !cleaned.isEmpty else {
            showToast("Hãy nhập ID TikTok trước")
            return
        }
        usernameInput = cleaned
        isConnectingTikTok = true
        defer { isConnectingTikTok = false }

        do {
            let st = try await APIClient.shared.connectTikTok(baseURL: serverURL, key: activeKey, deviceId: deviceId, username: cleaned)
            tiktokState = st
            saveLocalSnapshot()
            showToast("Đã kết nối @\(cleaned)")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    func disconnectTikTok() async {
        do {
            let st = try await APIClient.shared.disconnectTikTok(baseURL: serverURL, key: activeKey, deviceId: deviceId)
            tiktokState = st
            saveLocalSnapshot()
        } catch {
            showToast(error.localizedDescription)
        }
    }

    func loadGifts(forceRefresh: Bool) async {
        isLoadingGifts = true
        giftsError = ""
        defer { isLoadingGifts = false }

        do {
            let list = try await APIClient.shared.fetchGifts(baseURL: serverURL, key: activeKey, deviceId: deviceId, refresh: forceRefresh)
            allGifts = list
            if forceRefresh {
                showToast("Đã tải \(list.count) quà tặng TikTok")
            }
        } catch {
            giftsError = error.localizedDescription
        }
    }

    func loadSounds(preloadFiles: Bool) async {
        do {
            let list = try await APIClient.shared.fetchSounds(baseURL: serverURL, key: activeKey, deviceId: deviceId)
            sounds = list
            saveLocalSnapshot()
            if preloadFiles {
                for item in list {
                    _ = await ensureSoundCached(soundId: item.id, urlPath: item.url)
                }
            }
        } catch {}
    }

    func previewSound(soundId: String) async {
        guard !soundId.isEmpty, let item = sounds.first(where: { $0.id == soundId }) else {
            showToast("Chưa chọn âm thanh")
            return
        }
        if let localURL = await ensureSoundCached(soundId: item.id, urlPath: item.url) {
            fifoPlayer.enqueue(url: localURL, count: 1)
        } else {
            showToast("Không phát được âm thanh")
        }
    }

    func uploadAudioFile(fileName: String, data: Data) async -> SoundItem? {
        if data.count > 5 * 1024 * 1024 {
            showToast("File âm thanh tối đa 5 MB")
            return nil
        }
        do {
            let res = try await APIClient.shared.uploadSound(baseURL: serverURL, key: activeKey, deviceId: deviceId, fileName: fileName, data: data)
            if let list = res.sounds {
                sounds = list
            }
            if let uploaded = res.sound {
                _ = store.saveSoundData(data, soundId: uploaded.id, forKey: activeKey)
                saveLocalSnapshot()
                showToast("Đã tải âm thanh lên thành công")
                return uploaded
            }
        } catch {
            showToast(error.localizedDescription)
        }
        return nil
    }

    func saveGiftRule(_ rule: GiftRule) async {
        do {
            let updated = try await APIClient.shared.saveGiftRule(baseURL: serverURL, key: activeKey, deviceId: deviceId, rule: rule)
            rules = updated
            saveLocalSnapshot()
            showToast("Đã lưu: \(rule.giftName)")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    func deleteGiftRule(giftId: Int) async {
        do {
            let updated = try await APIClient.shared.deleteGiftRule(baseURL: serverURL, key: activeKey, deviceId: deviceId, giftId: giftId)
            rules = updated
            saveLocalSnapshot()
        } catch {
            showToast(error.localizedDescription)
        }
    }

    func saveLikeConfig(_ cfg: LikeConfig) async {
        do {
            let updated = try await APIClient.shared.saveInteractions(baseURL: serverURL, key: activeKey, deviceId: deviceId, like: cfg)
            interactions = updated
            saveLocalSnapshot()
            showToast("Đã lưu cài đặt Tap Tim")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    func saveFollowConfig(_ cfg: FollowConfig) async {
        do {
            let updated = try await APIClient.shared.saveInteractions(baseURL: serverURL, key: activeKey, deviceId: deviceId, follow: cfg)
            interactions = updated
            saveLocalSnapshot()
            showToast("Đã lưu cài đặt Follow")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    func saveShareConfig(_ cfg: ShareConfig) async {
        do {
            let updated = try await APIClient.shared.saveInteractions(baseURL: serverURL, key: activeKey, deviceId: deviceId, share: cfg)
            interactions = updated
            saveLocalSnapshot()
            showToast("Đã lưu cài đặt Share")
        } catch {
            showToast(error.localizedDescription)
        }
    }

    func sendTestEvent(type: String, giftId: Int? = nil, count: Int? = nil, likeCount: Int? = nil, toastMsg: String? = nil) async {
        do {
            try await APIClient.shared.sendTestEvent(baseURL: serverURL, key: activeKey, deviceId: deviceId, type: type, giftId: giftId, count: count, likeCount: likeCount)
            if let toastMsg = toastMsg {
                showToast(toastMsg)
            }
        } catch {
            showToast(error.localizedDescription)
        }
    }

    func giftImageURL(for rawIcon: String, useProxy: Bool) -> URL? {
        guard !rawIcon.isEmpty else { return nil }
        if !useProxy {
            return URL(string: rawIcon)
        }
        let encoded = rawIcon.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? rawIcon
        return try? APIClient.shared.makeURL(baseURL: serverURL, path: "/api/gift-img?u=\(encoded)")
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

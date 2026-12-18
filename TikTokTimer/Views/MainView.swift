import SwiftUI

struct MainView: View {
    @ObservedObject var vm: AppViewModel
    @ObservedObject var pip: PiPClockController
    @ObservedObject private var imageCache = GiftImageCache.shared

    @State private var showSettingsSheet = false
    @State private var showSetTimerSheet = false
    @State private var showAccountSheet = false
    @State private var showChatHistorySheet = false

    @State private var setHoursStr = "1"
    @State private var setMinutesStr = "0"
    @State private var setSecondsStr = "0"
    @State private var saveAsDefault = true

    @State private var bounceScale: CGFloat = 1.0
    @State private var shakeX: CGFloat = 0
    @State private var isPinnedToBottom = true

    init(vm: AppViewModel) {
        self.vm = vm
        self._pip = ObservedObject(wrappedValue: vm.pipController)
    }

    private var cyan: Color { Color(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0) }
    private var pink: Color { Color(red: 254.0/255.0, green: 44.0/255.0, blue: 85.0/255.0) }
    private var cardBg: Color { Color(red: 22.0/255.0, green: 25.0/255.0, blue: 34.0/255.0) }
    private var inputBg: Color { Color(red: 11.0/255.0, green: 13.0/255.0, blue: 20.0/255.0) }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                // Top Bar
                HStack(spacing: 10) {
                    Image("BrandLogo")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 34, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))

                    Text("TikTok Timer")
                        .font(.system(size: 19, weight: .heavy))
                        .foregroundColor(.white)

                    Spacer()

                    HStack(spacing: 6) {
                        Circle()
                            .fill(vm.tiktokState.status == "connected" ? Color.green : (vm.tiktokState.status == "connecting" ? Color.orange : Color.gray))
                            .frame(width: 7, height: 7)
                        Text(maskedKeyLabel(vm.activeKey))
                            .font(.caption.monospaced().weight(.bold))
                            .foregroundColor(Color.white.opacity(0.75))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 99, style: .continuous))

                    Button {
                        showAccountSheet = true
                    } label: {
                        Image(systemName: "person.badge.key.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(Color.white.opacity(0.82))
                            .padding(8)
                            .background(Color.white.opacity(0.08))
                            .clipShape(Circle())
                    }
                }
                .padding(.top, 4)

                // Khung Đồng Hồ Gọn Sạch (Quà + Chat + Mắt xem/Tym hiển thị hết trong PiP)
                VStack(spacing: 14) {
                    ZStack(alignment: .top) {
                        if let eff = vm.activeEffect {
                            Text(eff.deltaText)
                                .font(.system(size: 18, weight: .heavy, design: .monospaced))
                                .foregroundColor(eff.kind == "plus" ? cyan : (eff.kind == "floor60" ? .orange : pink))
                                .offset(y: -4)
                                .transition(.opacity)
                        }

                        Text(vm.clockText)
                            .font(.system(size: 46, weight: .heavy, design: .monospaced))
                            .foregroundColor(clockForegroundColor)
                            .scaleEffect(bounceScale)
                            .offset(x: shakeX)
                            .padding(.top, 16)
                            .padding(.bottom, 4)
                    }

                    HStack(spacing: 8) {
                        Button {
                            vm.toggleTimer()
                        } label: {
                            Text(vm.isRunning ? "Tạm dừng" : "Bắt đầu")
                                .font(.subheadline.weight(.heavy))
                                .foregroundColor(vm.isRunning ? .black : .white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(vm.isRunning ? Color.orange : Color(red: 22.0/255.0, green: 163.0/255.0, blue: 74.0/255.0))
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }

                        Button {
                            openSetTimerModal()
                        } label: {
                            Text("Đặt giờ")
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Color.white.opacity(0.11))
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }

                        Button {
                            vm.resetTimer()
                        } label: {
                            Text("Đặt lại")
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Color.white.opacity(0.11))
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
                .padding(18)
                .background(cardBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(timerBorderColor, lineWidth: vm.activeEffect == nil ? 1 : 2)
                )
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .onChange(of: vm.effectSequence) { _ in
                    runEffectAnimation()
                }

                // Khung Kết nối TikTok Live + Mở PiP ngay bên dưới
                VStack(alignment: .leading, spacing: 12) {
                    Text("Kết nối TikTok Live")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(Color.white.opacity(0.75))

                    HStack(spacing: 8) {
                        Text("@")
                            .font(.headline.weight(.bold))
                            .foregroundColor(Color.white.opacity(0.55))
                        TextField("Nhập ID TikTok (vd: tenkenh)", text: $vm.usernameInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .background(inputBg)
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(Color.white.opacity(0.12), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    HStack(spacing: 8) {
                        Button {
                            Task { await vm.connectTikTok() }
                        } label: {
                            Text(vm.isConnectingTikTok ? "Đang kết nối..." : (vm.tiktokState.status == "connected" ? "Kết nối lại" : "Kết nối"))
                                .font(.subheadline.weight(.heavy))
                                .foregroundColor(.white)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(
                                    LinearGradient(colors: [cyan, pink], startPoint: .leading, endPoint: .trailing)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .disabled(vm.isConnectingTikTok)

                        if vm.tiktokState.status == "connected" || vm.tiktokState.status == "connecting" {
                            Button {
                                vm.disconnectTikTok()
                            } label: {
                                Text("Ngắt")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundColor(.white)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 12)
                                    .background(Color.white.opacity(0.12))
                                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                        }
                    }

                    Text(tiktokStatusLabel)
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(tiktokStatusColor)

                    Button {
                        pip.togglePiP()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: pip.isPiPActive ? "pip.exit" : "pip.enter")
                                .font(.headline.weight(.bold))
                            Text(pip.isPiPActive ? "Đóng PiP" : "Mở PiP")
                                .font(.headline.weight(.heavy))
                        }
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(
                            LinearGradient(
                                colors: pip.isPiPActive
                                    ? [Color.orange, pink]
                                    : [Color(red: 14.0/255.0, green: 165.0/255.0, blue: 233.0/255.0), cyan],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }

                    HStack {
                        Text("PiP: \(pip.pipStatusText)")
                            .font(.caption)
                            .foregroundColor(Color.white.opacity(0.55))

                        Spacer()

                        Button {
                            showChatHistorySheet = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "text.bubble.fill")
                                Text("Lịch sử chat (\(vm.liveFeed.count))")
                            }
                            .font(.caption.weight(.bold))
                            .foregroundColor(cyan)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.08))
                            .clipShape(RoundedRectangle(cornerRadius: 99, style: .continuous))
                        }
                    }
                }
                .padding(16)
                .background(cardBg)
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color.white.opacity(0.1), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

                // Mục 2 gọn thành 1 nút duy nhất
                Button {
                    showSettingsSheet = true
                    if vm.allGifts.isEmpty {
                        Task { await vm.loadGifts(forceRefresh: false) }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "gift.fill")
                        Text("Set Quà & Sự kiện")
                            .font(.headline.weight(.heavy))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(cardBg)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Color.white.opacity(0.16), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .sheet(isPresented: $showSettingsSheet) {
            SettingsSheetView(vm: vm)
        }
        .sheet(isPresented: $showSetTimerSheet) {
            setTimerModalView
        }
        .sheet(isPresented: $showAccountSheet) {
            accountInfoModalView
        }
        .sheet(isPresented: $showChatHistorySheet) {
            chatHistoryModalView
        }
    }

    // MARK: - Lịch sử Chat & Sự Kiện (Kéo tay xem lại tin cũ)
    private var chatHistoryModalView: some View {
        NavigationStack {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(vm.tiktokState.status == "connected" ? Color.green : Color.gray)
                        .frame(width: 8, height: 8)
                    Text(vm.tiktokState.username.isEmpty ? "Chưa kết nối LIVE" : "@\(vm.tiktokState.username)")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                    Spacer()
                    Label(TimeFormatting.formatCount(vm.tiktokState.viewerCount), systemImage: "eye.fill")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundColor(cyan)
                    Label(TimeFormatting.formatCount(vm.tiktokState.totalLikes), systemImage: "heart.fill")
                        .font(.caption.monospacedDigit().weight(.bold))
                        .foregroundColor(pink)
                }
                .padding(.horizontal, 14)
                .padding(.top, 8)

                ScrollViewReader { proxy in
                    ZStack(alignment: .bottomTrailing) {
                        ScrollView(.vertical, showsIndicators: true) {
                            if vm.liveFeed.isEmpty {
                                Text("Chưa có tin nhắn hoặc quà tặng nào trong phiên này.")
                                    .font(.subheadline)
                                    .foregroundColor(.gray)
                                    .padding(.top, 80)
                                    .padding(.horizontal, 20)
                            } else {
                                LazyVStack(alignment: .leading, spacing: 8) {
                                    ForEach(vm.liveFeed) { item in
                                        chatHistoryRow(item)
                                    }
                                    Color.clear
                                        .frame(height: 1)
                                        .id("HIST_BOTTOM")
                                        .onAppear { isPinnedToBottom = true }
                                        .onDisappear { isPinnedToBottom = false }
                                }
                                .padding(14)
                            }
                        }
                        .onChange(of: vm.liveFeedVersion) { _ in
                            if isPinnedToBottom {
                                withAnimation(.easeOut(duration: 0.15)) {
                                    proxy.scrollTo("HIST_BOTTOM", anchor: .bottom)
                                }
                            }
                        }

                        if !isPinnedToBottom && !vm.liveFeed.isEmpty {
                            Button {
                                isPinnedToBottom = true
                                withAnimation(.easeOut(duration: 0.2)) {
                                    proxy.scrollTo("HIST_BOTTOM", anchor: .bottom)
                                }
                            } label: {
                                Label("Tin mới", systemImage: "arrow.down")
                                    .font(.caption.weight(.heavy))
                                    .foregroundColor(.black)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                    .background(cyan)
                                    .clipShape(RoundedRectangle(cornerRadius: 99, style: .continuous))
                                    .shadow(radius: 4)
                            }
                            .padding(14)
                        }
                    }
                }
            }
            .background(inputBg.ignoresSafeArea())
            .navigationTitle("Lịch sử LIVE")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { showChatHistorySheet = false }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func chatHistoryRow(_ item: LiveFeedItem) -> some View {
        switch item.kind {
        case .chat:
            (
                Text(item.username + ": ")
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(cyan)
                +
                Text(item.text)
                    .font(.subheadline)
                    .foregroundColor(.white)
            )
            .fixedSize(horizontal: false, vertical: true)

        case .gift:
            HStack(spacing: 8) {
                CachedGiftIconView(cache: imageCache, url: item.giftIcon, size: 24)
                (
                    Text(item.username)
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.yellow)
                    +
                    Text(" tặng \(item.giftName)")
                        .font(.subheadline)
                        .foregroundColor(.white)
                )
                Spacer(minLength: 4)
                Text("x\(item.giftCount)")
                    .font(.subheadline.monospacedDigit().weight(.heavy))
                    .foregroundColor(.yellow)
                if !item.deltaBadge.isEmpty {
                    Text(item.deltaBadge)
                        .font(FontHelper.luckiestGuySwiftUIFont(size: 13))
                        .foregroundColor(item.deltaIsPositive ? cyan : pink)
                }
            }
            .padding(8)
            .background(pink.opacity(0.2))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

        case .follow:
            Label {
                Text("\(item.username) \(item.text)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(pink)
            } icon: {
                Image(systemName: "person.badge.plus.fill")
                    .foregroundColor(pink)
            }

        case .share:
            Label {
                Text("\(item.username) \(item.text)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(cyan)
            } icon: {
                Image(systemName: "arrowshape.turn.up.right.fill")
                    .foregroundColor(cyan)
            }

        case .member:
            Label {
                Text("\(item.username) \(item.text)")
                    .font(.caption)
                    .foregroundColor(Color.white.opacity(0.6))
            } icon: {
                Image(systemName: "sparkles")
                    .foregroundColor(Color.white.opacity(0.45))
            }
        }
    }

    private var clockForegroundColor: Color {
        guard let eff = vm.activeEffect else { return .white }
        if eff.kind == "plus" { return cyan }
        if eff.kind == "floor60" { return .orange }
        return pink
    }

    private var timerBorderColor: Color {
        guard let eff = vm.activeEffect else { return Color.white.opacity(0.1) }
        if eff.kind == "plus" { return cyan.opacity(0.85) }
        if eff.kind == "floor60" { return Color.orange.opacity(0.85) }
        return pink.opacity(0.85)
    }

    private var tiktokStatusLabel: String {
        switch vm.tiktokState.status {
        case "connected":
            let v = TimeFormatting.formatCount(vm.tiktokState.viewerCount)
            let l = TimeFormatting.formatCount(vm.tiktokState.totalLikes)
            return "Đã kết nối LIVE @\(vm.tiktokState.username) (\(v) xem • \(l) tym)"
        case "connecting":
            return vm.tiktokState.error.isEmpty ? "Đang kết nối @\(vm.tiktokState.username)..." : vm.tiktokState.error
        case "error":
            return vm.tiktokState.error.isEmpty ? "Không kết nối được LIVE" : vm.tiktokState.error
        default:
            return "Chưa kết nối LIVE"
        }
    }

    private var tiktokStatusColor: Color {
        switch vm.tiktokState.status {
        case "connected": return Color(red: 74.0/255.0, green: 222.0/255.0, blue: 128.0/255.0)
        case "connecting": return .orange
        case "error": return Color(red: 1.0, green: 110.0/255.0, blue: 140.0/255.0)
        default: return Color.white.opacity(0.6)
        }
    }

    private func maskedKeyLabel(_ key: String) -> String {
        if key.count <= 4 { return key }
        return "KEY ••••" + String(key.suffix(4))
    }

    private func openSetTimerModal() {
        let total = max(60, Int(vm.defaultSeconds))
        setHoursStr = String(total / 3600)
        setMinutesStr = String((total % 3600) / 60)
        setSecondsStr = String(total % 60)
        showSetTimerSheet = true
    }

    private func runEffectAnimation() {
        guard let eff = vm.activeEffect else { return }
        if eff.kind == "plus" {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.45)) {
                bounceScale = 1.14
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
                withAnimation(.easeOut(duration: 0.25)) {
                    bounceScale = 1.0
                }
            }
        } else {
            withAnimation(.easeInOut(duration: 0.08)) {
                shakeX = -9
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                withAnimation(.easeInOut(duration: 0.08)) {
                    shakeX = 9
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                withAnimation(.easeOut(duration: 0.12)) {
                    shakeX = 0
                }
            }
        }
    }

    private var setTimerModalView: some View {
        NavigationStack {
            VStack(spacing: 16) {
                HStack(spacing: 10) {
                    hmsField(title: "Giờ", text: $setHoursStr)
                    hmsField(title: "Phút", text: $setMinutesStr)
                    hmsField(title: "Giây", text: $setSecondsStr)
                }

                Toggle("Lưu làm mặc định khi bấm Đặt lại", isOn: $saveAsDefault)
                    .tint(cyan)
                    .foregroundColor(.white)

                Button {
                    let h = max(0, Int(setHoursStr) ?? 0)
                    let m = max(0, Int(setMinutesStr) ?? 0)
                    let s = max(0, Int(setSecondsStr) ?? 0)
                    let totalSec = max(1, h * 3600 + m * 60 + s)
                    vm.setTimer(seconds: totalSec, saveDefault: saveAsDefault)
                    showSetTimerSheet = false
                } label: {
                    Text("Xác nhận")
                        .font(.headline.weight(.heavy))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(Color.yellow)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Spacer()
            }
            .padding(20)
            .background(Color(red: 13.0/255.0, green: 15.0/255.0, blue: 20.0/255.0).ignoresSafeArea())
            .navigationTitle("Đặt thời gian đồng hồ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { showSetTimerSheet = false }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var accountInfoModalView: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Chế độ chạy:")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.gray)
                    Text("Độc lập 100% trên iPhone (Wi-Fi / 4G, không cần PC/Server)")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(cyan)

                    Text("Key đang kích hoạt:")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.gray)
                        .padding(.top, 6)
                    Text(vm.activeKey)
                        .font(.footnote.monospaced().weight(.bold))
                        .foregroundColor(.white)

                    Text("Mã thiết bị iPhone (Keychain):")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.gray)
                        .padding(.top, 6)
                    Text(vm.deviceId)
                        .font(.caption2.monospaced())
                        .foregroundColor(Color.white.opacity(0.65))

                    Text("Dữ liệu đã lưu riêng cho Key này:")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.gray)
                        .padding(.top, 6)
                    Text("\(vm.rules.count) quy tắc quà • \(vm.customSounds.count) âm thanh tải lên")
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(.white)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(cardBg)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                Button {
                    showAccountSheet = false
                    vm.switchToAnotherKey()
                } label: {
                    Text("Đổi sang Key khác")
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(pink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(pink.opacity(0.16))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Spacer()
            }
            .padding(20)
            .background(Color(red: 13.0/255.0, green: 15.0/255.0, blue: 20.0/255.0).ignoresSafeArea())
            .navigationTitle("Thông tin Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { showAccountSheet = false }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func hmsField(title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundColor(.gray)
            TextField("0", text: text)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.center)
                .font(.title3.monospacedDigit().weight(.bold))
                .foregroundColor(.white)
                .padding(.vertical, 10)
                .background(Color(red: 22.0/255.0, green: 25.0/255.0, blue: 34.0/255.0))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .frame(maxWidth: .infinity)
    }
}

private struct CachedGiftIconView: View {
    @ObservedObject var cache: GiftImageCache
    let url: String
    let size: CGFloat

    var body: some View {
        let _ = cache.revision
        if let uiImg = cache.cachedImage(primaryUrl: url) {
            Image(uiImage: uiImg)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.08))
                Image(systemName: "gift.fill")
                    .font(.system(size: size * 0.45))
                    .foregroundColor(Color.white.opacity(0.45))
            }
            .frame(width: size, height: size)
            .onAppear {
                if !url.isEmpty {
                    cache.prefetchUrl(url)
                }
            }
        }
    }
}

import SwiftUI

struct MainView: View {
    @ObservedObject var vm: AppViewModel
    @ObservedObject var pip: PiPClockController

    @State private var showSettingsSheet = false
    @State private var showSetTimerSheet = false
    @State private var showServerSheet = false

    @State private var setHoursStr = "1"
    @State private var setMinutesStr = "0"
    @State private var setSecondsStr = "0"
    @State private var saveAsDefault = true
    @State private var draftServerURL = ""

    @State private var bounceScale: CGFloat = 1.0
    @State private var shakeX: CGFloat = 0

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
                            .fill(vm.isSSEConnected ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(maskedKeyLabel(vm.activeKey))
                            .font(.caption.monospaced().weight(.bold))
                            .foregroundColor(Color.white.opacity(0.72))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.08))
                    .clipShape(RoundedRectangle(cornerRadius: 99, style: .continuous))

                    Button {
                        draftServerURL = vm.serverURL
                        showServerSheet = true
                    } label: {
                        Image(systemName: "gearshape.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundColor(Color.white.opacity(0.8))
                            .padding(8)
                            .background(Color.white.opacity(0.08))
                            .clipShape(Circle())
                    }
                }
                .padding(.top, 4)

                // Khung Đồng Hồ Tối Giản + Hiệu ứng nảy/rung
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
                            Task { await vm.toggleTimer() }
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
                            Task { await vm.resetTimer() }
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
                                Task { await vm.disconnectTikTok() }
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

                    Text("PiP: \(pip.pipStatusText)")
                        .font(.caption)
                        .foregroundColor(Color.white.opacity(0.55))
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
        .sheet(isPresented: $showSettingsSheet) {
            SettingsSheetView(vm: vm)
        }
        .sheet(isPresented: $showSetTimerSheet) {
            setTimerModalView
        }
        .sheet(isPresented: $showServerSheet) {
            serverSettingsModalView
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
            return "Đã kết nối LIVE @\(vm.tiktokState.username) (\(vm.tiktokState.viewerCount) xem)"
        case "connecting":
            return "Đang kết nối @\(vm.tiktokState.username)..."
        case "error":
            return vm.tiktokState.error.isEmpty ? "Không kết nối được LIVE" : vm.tiktokState.error
        default:
            return "Chưa kết nối LIVE"
        }
    }

    private var tiktokStatusColor: Color {
        switch vm.tiktokState.status {
        case "connected": return Color(red: 74.0/255.0, green: 222.0/255.0, blue: 128.0/255.0)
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
                    Task {
                        await vm.setTimer(seconds: totalSec, saveDefault: saveAsDefault)
                        showSetTimerSheet = false
                    }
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

    private var serverSettingsModalView: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text("Địa chỉ Server NodeJS")
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(.white)

                TextField("http://192.168.1.67:8090", text: $draftServerURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.subheadline.monospaced())
                    .foregroundColor(.white)
                    .padding(12)
                    .background(Color(red: 22.0/255.0, green: 25.0/255.0, blue: 34.0/255.0))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                Button {
                    Task {
                        await vm.updateServerURL(draftServerURL)
                        showServerSheet = false
                    }
                } label: {
                    Text("Lưu & Kết nối lại")
                        .font(.headline.weight(.bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(LinearGradient(colors: [cyan, pink], startPoint: .leading, endPoint: .trailing))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                Divider().background(Color.white.opacity(0.15))

                VStack(alignment: .leading, spacing: 6) {
                    Text("Key đang kích hoạt (1-1 thiết bị):")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.gray)
                    Text(vm.activeKey)
                        .font(.footnote.monospaced().weight(.bold))
                        .foregroundColor(.white)
                    Text("Mã thiết bị iPhone (Keychain):")
                        .font(.caption.weight(.bold))
                        .foregroundColor(.gray)
                        .padding(.top, 4)
                    Text(vm.deviceId)
                        .font(.caption2.monospaced())
                        .foregroundColor(Color.white.opacity(0.65))
                }

                Spacer()
            }
            .padding(20)
            .background(Color(red: 13.0/255.0, green: 15.0/255.0, blue: 20.0/255.0).ignoresSafeArea())
            .navigationTitle("Thông tin & Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { showServerSheet = false }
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

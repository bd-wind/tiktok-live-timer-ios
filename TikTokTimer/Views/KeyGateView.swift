import SwiftUI

struct KeyGateView: View {
    @ObservedObject var vm: AppViewModel
    @State private var showServerConfig = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Spacer(minLength: 48)

                VStack(spacing: 16) {
                    Image("BrandLogo")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 96, height: 96)
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .shadow(color: Color(red: 254.0/255.0, green: 44.0/255.0, blue: 85.0/255.0).opacity(0.32), radius: 16, y: 8)

                    Text("TikTok Timer")
                        .font(.system(size: 26, weight: .heavy))
                        .foregroundColor(.white)

                    Text("Nhập Key kích hoạt (1 Key / 1 iPhone • tự lưu giao diện riêng)")
                        .font(.footnote.weight(.medium))
                        .foregroundColor(Color.white.opacity(0.68))
                        .multilineTextAlignment(.center)

                    TextField("TTK-XXXX-XXXX-XXXX", text: $vm.keyInput)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.system(size: 16, weight: .bold, design: .monospaced))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 13)
                        .background(Color(red: 11.0/255.0, green: 13.0/255.0, blue: 20.0/255.0))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(Color.white.opacity(0.16), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                    Button {
                        Task {
                            await vm.activateKey()
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if vm.isCheckingAuth {
                                ProgressView()
                                    .tint(.white)
                            }
                            Text(vm.isCheckingAuth ? "Đang kiểm tra..." : "Kích hoạt")
                                .font(.headline.weight(.heavy))
                                .foregroundColor(.white)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(
                            LinearGradient(
                                colors: [
                                    Color(red: 37.0/255.0, green: 244.0/255.0, blue: 238.0/255.0),
                                    Color(red: 254.0/255.0, green: 44.0/255.0, blue: 85.0/255.0)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                    .disabled(vm.isCheckingAuth)

                    if !vm.keyError.isEmpty {
                        Text(vm.keyError)
                            .font(.footnote.weight(.bold))
                            .foregroundColor(Color(red: 1.0, green: 110.0/255.0, blue: 140.0/255.0))
                            .multilineTextAlignment(.center)
                    }

                    DisclosureGroup("Cấu hình địa chỉ Server", isExpanded: $showServerConfig) {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("http://192.168.1.67:8090", text: $vm.serverURL)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.footnote.monospaced())
                                .foregroundColor(.white)
                                .padding(10)
                                .background(Color(red: 11.0/255.0, green: 13.0/255.0, blue: 20.0/255.0))
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            Text("Mã thiết bị: \(vm.deviceId)")
                                .font(.caption2.monospaced())
                                .foregroundColor(Color.white.opacity(0.45))
                        }
                        .padding(.top, 8)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Color.white.opacity(0.65))
                    .padding(.top, 6)
                }
                .padding(24)
                .background(Color(red: 22.0/255.0, green: 25.0/255.0, blue: 34.0/255.0))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                .padding(.horizontal, 18)

                Spacer(minLength: 40)
            }
        }
    }
}

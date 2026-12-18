import SwiftUI

struct ContentView: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        ZStack {
            Color(red: 13.0/255.0, green: 15.0/255.0, blue: 20.0/255.0)
                .ignoresSafeArea()

            // Khung Video Layer ẩn tinh tế giúp iOS AVPictureInPictureController luôn sẵn sàng mở PiP 1 chạm
            SampleBufferHostView(view: vm.pipController.containerView)
                .frame(width: 160, height: 130)
                .opacity(0.01)
                .allowsHitTesting(false)

            if vm.isCheckingAuth && !vm.isAuthenticated {
                VStack(spacing: 14) {
                    Image("BrandLogo")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 82, height: 82)
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    ProgressView()
                        .tint(.white)
                    Text("Đang kiểm tra Key...")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.gray)
                }
            } else if vm.isAuthenticated {
                MainView(vm: vm)
            } else {
                KeyGateView(vm: vm)
            }

            if let toast = vm.toastMessage {
                VStack {
                    Spacer()
                    Text(toast)
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color(red: 28.0/255.0, green: 31.0/255.0, blue: 44.0/255.0))
                        .overlay(
                            RoundedRectangle(cornerRadius: 99, style: .continuous)
                                .stroke(Color.white.opacity(0.18), lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 99, style: .continuous))
                        .padding(.bottom, 26)
                }
                .transition(.opacity)
                .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: vm.toastMessage)
    }
}

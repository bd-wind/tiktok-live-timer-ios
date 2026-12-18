import SwiftUI

@main
struct TikTokTimerApp: App {
    @StateObject private var vm = AppViewModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(vm: vm)
                .preferredColorScheme(.dark)
        }
        .onChange(of: scenePhase) { newPhase in
            vm.handleScenePhaseChange(newPhase)
        }
    }
}

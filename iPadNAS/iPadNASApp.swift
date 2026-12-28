import SwiftUI

@main
struct iPadNASApp: App {
    @StateObject private var viewModel = ServerViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(viewModel)
                .onAppear {
                    UIApplication.shared.isIdleTimerDisabled = viewModel.keepScreenAwake
                    viewModel.startServerIfEnabled()
                }
                .onChange(of: viewModel.keepScreenAwake) { newValue in
                    UIApplication.shared.isIdleTimerDisabled = newValue
                }
        }
    }
}

import SwiftUI

/// The app's whole window: the main screen, the splash over it at launch, then the first-run
/// tutorial once the splash has gone. Shared by the iOS app (`LFOHeroApp`) and the Mac app
/// (`OP1LFOHeroMacApp`); each supplies the `AppState` and `TourController`.
struct AppRootView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var tour: TourController
    @State private var showSplash = true

    var body: some View {
        ZStack {
            ContentView()

            if showSplash {
                SplashScreenView()
                    .transition(.opacity)
            }
        }
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                withAnimation(.easeOut(duration: 0.4)) { showSplash = false }
                // After the fade, not during it. MIDI auto-connect carries on underneath.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    tour.startIfNeeded(caps: appState.tourCaps)
                    appState.startScreenshotDemoIfRequested()
                }
            }
        }
    }
}

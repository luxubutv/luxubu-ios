import SwiftUI
import AVFoundation

@main
struct LuXuBuTVAppleTVApp: App {
    @StateObject private var appState = TvAppState()

    init() {
        configureAudioSession()
        LocalProxyServer.shared.startIfNeeded()
    }

    var body: some Scene {
        WindowGroup {
            TvRootView()
                .environmentObject(appState)
                .preferredColorScheme(.dark)
        }
    }

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, options: [])
            try session.setActive(true)
        } catch {
            // Non-fatal
        }
    }
}

struct TvRootView: View {
    @EnvironmentObject var appState: TvAppState
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            TvTheme.backgroundGradient

            if appState.isLoading && appState.sources.isEmpty {
                VStack(spacing: 28) {
                    Image("LuXuBuLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(height: 82)
                    ProgressView()
                        .scaleEffect(1.5)
                    Text("Đang kết nối LuXuBu TV...")
                        .font(.title3)
                        .foregroundColor(TvTheme.textSecondary)
                }
            } else if appState.needsActivation {
                TvActivationView(isModal: false)
            } else {
                TvHomeView()
            }
        }
        .task {
            await appState.bootstrap()
        }
        .onChange(of: scenePhase) { newPhase in
            if newPhase == .active {
                appState.handleReturnToForeground()
            }
        }
        .sheet(isPresented: $appState.showUpdateSheet) {
            if let upd = appState.pendingUpdate {
                TvUpdateSheetView(update: upd, isRequired: appState.updateRequired) {
                    appState.dismissUpdateForSession()
                }
                .interactiveDismissDisabled(appState.updateRequired)
            }
        }
    }
}

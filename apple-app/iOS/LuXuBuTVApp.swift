import SwiftUI
import AVFoundation

@main
struct LuXuBuTVApp: App {
    @StateObject private var appState = AppState()

    init() {
        configureAudioSession()
        LocalProxyServer.shared.startIfNeeded()
    }

    var body: some Scene {
        WindowGroup {
            RootContainerView()
                .environmentObject(appState)
                .preferredColorScheme(.dark)
        }
    }

    private func configureAudioSession() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, policy: .longFormVideo, options: [])
            try session.setActive(true)
        } catch {
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .moviePlayback, options: [])
                try session.setActive(true)
            } catch {
                // Non-fatal
            }
        }
    }
}

struct RootContainerView: View {
    @EnvironmentObject var appState: AppState
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            LxbTheme.backgroundGradient

            if appState.isLoading && appState.sources.isEmpty {
                VStack(spacing: 18) {
                    BrandedLogoView(height: 54)
                    ProgressView()
                        .tint(LxbTheme.accentCyan)
                        .scaleEffect(1.2)
                    Text("Đang kết nối LuXuBu TV...")
                        .font(.subheadline)
                        .foregroundColor(LxbTheme.textSecondary)
                }
            } else if appState.needsActivation {
                ActivationView(isModal: false)
            } else {
                HomeView()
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
                UpdateSheetView(update: upd, isRequired: appState.updateRequired) {
                    appState.dismissUpdateForSession()
                }
                .interactiveDismissDisabled(appState.updateRequired)
            }
        }
    }
}

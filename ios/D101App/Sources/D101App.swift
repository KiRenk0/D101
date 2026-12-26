import SwiftUI
import D101Core

@main
struct D101MainApp: App {
    @StateObject private var app = AppState()

    var body: some SwiftUI.Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .preferredColorScheme(app.prefs.mode.colorScheme)
                .tint(D101Theme.palette(for: app.prefs.theme, scheme: app.prefs.mode == .dark ? .dark : .light).accent)
                .onOpenURL { url in
                    app.handleIncomingUrl(url)
                }
                .task {
                    await app.runStartupUpdateCheck()
                }
                .sheet(item: $app.updatePrompt) { release in
                    UpdatePromptSheet(release: release)
                        .environmentObject(app)
                }
                .alert("提示", isPresented: Binding(
                    get: { app.alertMessage != nil },
                    set: {
                        if !$0 {
                            app.alertMessage = nil
                            app.flushDeferredUpdatePrompt()
                        }
                    }
                )) {
                    Button("好", role: .cancel) {
                        app.alertMessage = nil
                        app.flushDeferredUpdatePrompt()
                    }
                } message: {
                    Text(app.alertMessage ?? "")
                }
                .overlay(alignment: .bottom) {
                    if let toast = app.toastMessage {
                        Text(toast)
                            .font(.subheadline)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(.bottom, 64)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                            .onAppear {
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) {
                                    withAnimation { app.toastMessage = nil }
                                }
                            }
                    }
                }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var app: AppState

    var body: some View {
        Group {
            if let host = app.activeHostTable {
                PlayHostContainerView(table: host)
            } else if let guest = app.activeGuestTable {
                PlayGuestContainerView(table: guest)
            } else {
                TabView(selection: $app.selectedTab) {
                    HomeGamesView()
                        .tabItem { Label("跑团", systemImage: "dice") }
                        .tag(0)
                    CharactersView()
                        .tabItem { Label("角色卡", systemImage: "person.text.rectangle") }
                        .tag(1)
                    LibraryView()
                        .tabItem { Label("资料库", systemImage: "books.vertical") }
                        .tag(2)
                    SettingsView()
                        .tabItem { Label("设置", systemImage: "gearshape") }
                        .tag(3)
                }
            }
        }
        .sheet(isPresented: $app.showJoinSheet) {
            JoinRoomView(prefill: app.pendingRoomLink)
                .environmentObject(app)
        }
    }
}

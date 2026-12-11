import SwiftUI
import NexioDomain

public struct RootView: View {
    @EnvironmentObject private var app: AppContainer
    /// Dark navy is the default appearance; the owner can still pick light or follow the system in Settings.
    @AppStorage("theme") private var theme = "dark"
    @Environment(\.colorScheme) private var systemScheme

    public init() {}

    private var scheme: ColorScheme? { theme == "dark" ? .dark : theme == "light" ? .light : nil }

    @State private var splashDone = false
    @Environment(\.scenePhase) private var scenePhase

    public var body: some View {
        Group {
            if !splashDone || app.onboardingDone == nil || app.accessGranted == nil {
                SplashView()
            } else if app.accessGranted == false {
                AccessGateView()
            } else if app.onboardingDone == false {
                OnboardingView()
            } else {
                tabs
            }
        }
        .tint(Nexio.primaryText)
        .preferredColorScheme(scheme)
        .task { try? await Task.sleep(for: .milliseconds(900)); splashDone = true }
        .task {
            // While the app is open, what has fallen due is checked every minute (the app can only act while it is open).
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if scenePhase == .active, app.accessGranted == true { await app.autopilot.runDue() }
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .background { BackgroundWork.schedule() }
            // Whatever the autopilot has due is made (and posted) while the app is open; it only does anything when switched on.
            if phase == .active, app.accessGranted == true {
                Task {
                    await AutopilotNotifier.sync(await app.autopilot.plan())
                    await app.autopilot.runDue()
                }
            }
        }
        .id(app.language ?? "system")   // Rebuild the tree when the language changes.
    }

    private var tabs: some View {
        // Settings is not a tab: it opens from the Home header.
        TabView(selection: $app.selectedTab) {
            NavigationStack { DashboardView() }.tabItem { Label(tr("shell_tab_dashboard_label"), systemImage: "house") }.tag(0)
            NavigationStack { AgentsView() }.tabItem { Label(tr("shell_tab_agents_label"), systemImage: "sparkles") }.tag(1)
            NavigationStack { ContentCalendarView() }.tabItem { Label(tr("shell_tab_calendar_label"), systemImage: "calendar") }.tag(2)
            NavigationStack { VideoStudioView() }.tabItem { Label(tr("shell_tab_video_label"), systemImage: "film") }.tag(3)
            NavigationStack { InsightsView() }.tabItem { Label(tr("shell_tab_analytics_label"), systemImage: "chart.line.uptrend.xyaxis") }.tag(4)
        }
        .toolbarBackground(Nexio.backgroundSecondary(scheme ?? systemScheme), for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
    }
}

/// Shown for a moment at launch while the saved state is read.
struct SplashView: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(spacing: 14) {
            Image("Logo", bundle: .main).resizable().scaledToFit().frame(width: 120, height: 120)
                .clipShape(RoundedRectangle(cornerRadius: 27)).accessibilityHidden(true)
            Text(Brand.product).font(.title2.bold())
            Text(Brand.slogan).font(.footnote).foregroundStyle(Nexio.accent)
            Text(Brand.company).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Nexio.background(scheme))
        .accessibilityElement(children: .combine)
    }
}

/// Screens that exist on Android and are not ported yet. They say so instead of pretending.
struct ComingSoonView: View {
    let title: String
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "hammer").font(.largeTitle).foregroundStyle(Nexio.primary).accessibilityHidden(true)
            Text(title).font(.title3.bold())
            Text(t("Not available on iOS yet.", "Пока недоступно на iOS.", "iOS'da hali mavjud emas.")).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(title)
    }
}

/// Re-reads an AsyncStream into view state for as long as the view is on screen.
struct Live<Value: Sendable, Content: View>: View {
    let initial: Value
    let stream: () -> AsyncStream<Value>
    @ViewBuilder let content: (Value) -> Content
    @State private var value: Value?

    var body: some View {
        content(value ?? initial).task { for await v in stream() { value = v } }
    }
}

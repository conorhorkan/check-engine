import SwiftUI

@main
struct CheckEngineApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @AppStorage("username") private var username = ""
    @AppStorage("onboarded") private var onboarded = false
    @StateObject private var store = AppStore.shared
    @StateObject private var router = Router.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if NSClassFromString("XCTestCase") != nil { Text("Running tests") }   // keep the engine and network free
                else if username.isEmpty || !onboarded { OnboardingView() } else { MainView() }
            }
            .environmentObject(store)
            .environmentObject(router)
            .preferredColorScheme(.dark)
            .dynamicTypeSize(...AppFont.largest)
            .tint(Theme.green)
            .onChange(of: phase, initial: true) { _, p in
                guard NSClassFromString("XCTestCase") == nil else { return }
                if p == .active { store.arrived(); Task { await Backend.finishDeleting() } }   // a "Delete my data" made offline
                if p == .background { store.left() }
            }
        }
    }
}

enum Route: Hashable {
    case report(String)
    case review(String, Int)
    case playOut(fen: String, elo: Int, white: Bool, title: String)
    case threats
    case finish
    case closer
    case critical
    case loop
    case coach
    case train
    case games(day: Date?, speed: String)
}

/// Where taps on notifications land.
@MainActor
final class Router: ObservableObject {
    static let shared = Router()
    @Published var tab = MainView.Tab.today
    @Published var todayPath: [Route] = []
    @Published var puzzlesPath: [Route] = []
    @Published var startSession = false
    @Published var startReview = false       // openings review, as part of a session
    @Published var puzzleTheme: String?      // show only this kind of puzzle

    /// The game a "/report" route is about.
    nonisolated static func game(in route: String) -> String? {
        guard let u = URLComponents(string: "ce://x" + route), u.path == "/report" else { return nil }
        return u.queryItems?.first { $0.name == "game" }?.value
    }

    func open(_ route: String) {
        guard let u = URLComponents(string: "ce://x" + route) else { return }
        switch u.path {
        case "/report":
            tab = .today
            if let g = Self.game(in: route) {
                todayPath = [.report(g)]
                AppStore.shared.reviewFirst(g)
            }
        case "/stats": tab = .stats
        case "/session": SessionFlow.shared.start(AppStore.shared); if !SessionFlow.shared.active { tab = .puzzles }
        case "/puzzles": tab = .puzzles
        case "/openings": tab = .openings
        default: tab = .today; todayPath = []
        }
    }
}

/// Four tabs with the demo's text tab bar: Today, Puzzles, Openings, Stats.
struct MainView: View {
    enum Tab: String, CaseIterable { case today = "Today", puzzles = "Puzzles", openings = "Openings", stats = "Stats" }
    @EnvironmentObject private var router: Router
    @EnvironmentObject private var store: AppStore
    @Environment(\.scenePhase) private var phase
    @State private var openingsSeen = false     // from the first visit on it stays, so a review survives a look at another tab

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                NavigationStack(path: $router.todayPath) {
                    TodayView()
                        .toolbar(.hidden, for: .navigationBar)
                        .navigationDestination(for: Route.self, destination: destination)
                }
                .opacity(router.tab == .today ? 1 : 0).allowsHitTesting(router.tab == .today)
                NavigationStack(path: $router.puzzlesPath) {
                    PuzzlesView()
                        .toolbar(.hidden, for: .navigationBar)
                        .navigationDestination(for: Route.self, destination: destination)
                }
                .opacity(router.tab == .puzzles ? 1 : 0).allowsHitTesting(router.tab == .puzzles)
                if router.tab == .openings || openingsSeen {
                    NavigationStack { OpeningsView().toolbar(.hidden, for: .navigationBar) }
                        .opacity(router.tab == .openings ? 1 : 0).allowsHitTesting(router.tab == .openings)
                }
                if router.tab == .stats { NavigationStack { StatsView().toolbar(.hidden, for: .navigationBar) } }
            }
            .frame(maxHeight: .infinity)
            SessionBar()
            tabBar
        }
        .background(Theme.bg)
        .onChange(of: phase) { _, p in if p == .active { Task { await store.refresh() } } }
        .onChange(of: router.tab, initial: true) { _, t in if t == .openings { openingsSeen = true } }
        .task { Notifications.syncWithBackend() }
    }

    @ViewBuilder func destination(_ r: Route) -> some View {
        switch r {
        case .report(let id): ReportView(id: id)
        case .review(let id, let ply): ReviewView(id: id, startPly: ply)
        case .playOut(let fen, let elo, let white, let title): PlayOutView(fen: fen, elo: elo, playWhite: white, title: title)
        case .threats: ThreatSpotterView()
        case .finish: FinishView()
        case .closer: CloserView()
        case .critical: CriticalView()
        case .loop: LoopView()
        case .coach: CoachView()
        case .train: TrainView()
        case .games(let day, let speed): GamesView(day: day, speed: speed)
        }
    }

    private var tabBar: some View {
        HStack {
            ForEach(Tab.allCases, id: \.self) { t in
                Button {
                    if router.tab == t { if t == .today { router.todayPath = [] } else if t == .puzzles { router.puzzlesPath = [] } }
                    router.tab = t
                } label: {
                    VStack(spacing: 8) {
                        Capsule().fill(router.tab == t ? Theme.green : .clear).frame(width: 26, height: 3)
                        Text(t.rawValue).font(.app(size: 14, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                            .foregroundStyle(router.tab == t ? .white : Theme.muted)
                    }
                    .frame(maxWidth: .infinity).padding(.bottom, 6)
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(router.tab == t ? .isSelected : [])
            }
        }
        .padding(.top, 2)
        .background(Theme.card.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

/// Back button + serif title used on pushed screens.
struct ScreenHeader: View {
    let label: String
    let title: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            Button { dismiss() } label: {
                Image(systemName: "chevron.left").font(.app(size: 16, weight: .bold)).foregroundStyle(Theme.muted)
                    .frame(width: 38, height: 38).background(Theme.card, in: Circle())
            }
            .accessibilityLabel("Back")
            VStack(alignment: .leading, spacing: 4) {
                SectionLabel(text: label).lineLimit(1).minimumScaleFactor(0.7)
                Text(title).font(Theme.title(24)).lineLimit(1).minimumScaleFactor(0.7)
            }
            Spacer()
        }
        .padding(.top, 8)
    }
}

/// A full-width green button.
struct PrimaryButton: View {
    let title: String
    var color: Color = Theme.green
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(.app(size: 16, weight: .bold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity).padding(.vertical, 14)
                .background(color, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

struct Card<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
    }
}

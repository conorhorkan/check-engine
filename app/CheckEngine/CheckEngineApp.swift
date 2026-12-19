import SwiftUI

@main
struct CheckEngineApp: App {
    @AppStorage("username") private var username = ""

    var body: some Scene {
        WindowGroup {
            Group {
                if username.isEmpty { UsernameView() } else { MainView() }
            }
            .preferredColorScheme(.dark)
            .tint(Theme.green)
        }
    }
}

/// Four tabs with the demo's text tab bar: Today, Puzzles, Openings, Stats.
struct MainView: View {
    enum Tab: String, CaseIterable { case today = "Today", puzzles = "Puzzles", openings = "Openings", stats = "Stats" }
    @State private var tab = Tab.today

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                switch tab {
                case .today: TodayView(startSession: { tab = .puzzles })
                case .puzzles: ComingNext(title: "Puzzles", note: "Puzzles from your own mistakes, once Stockfish is on board.")
                case .openings: ComingNext(title: "Openings", note: "Your openings book, built from your games and master moves.")
                case .stats: ComingNext(title: "Stats", note: "Rating, blunders per game and clock use, each with a goal.")
                }
            }
            .frame(maxHeight: .infinity)
            tabBar
        }
        .background(Theme.bg)
    }

    private var tabBar: some View {
        HStack {
            ForEach(Tab.allCases, id: \.self) { t in
                Button { tab = t } label: {
                    VStack(spacing: 8) {
                        Capsule().fill(tab == t ? Theme.green : .clear).frame(width: 26, height: 3)
                        Text(t.rawValue).font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(tab == t ? .white : Theme.muted)
                    }
                    .frame(maxWidth: .infinity).padding(.bottom, 6)
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(tab == t ? .isSelected : [])
            }
        }
        .padding(.top, 2)
        .background(Theme.card.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

struct ComingNext: View {
    let title: String, note: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(Theme.title())
            Text(note).font(.system(size: 15)).foregroundStyle(Theme.muted)
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16).padding(.top, 8)
        .background(Theme.bg)
    }
}

import SwiftUI

struct TodayView: View {
    @AppStorage("username") private var username = ""
    @AppStorage("speed") private var speed = "rapid"
    @StateObject private var model = TodayModel()
    @EnvironmentObject private var store: AppStore
    @State private var showSettings = false
    @ObservedObject private var flow = SessionFlow.shared
    @Environment(\.scenePhase) private var scene

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                header
                if case .failed(let message) = model.phase { banner(message) }
                else if let message = store.loadError { banner(message) }
                FlapRow(label: "WON", value: value(model.won), delay: 0.2)
                FlapRow(label: "LOST", value: value(model.lost), delay: 0.46)
                FlapRow(label: "DRAWN", value: value(model.drawn), delay: 0.72)
                FlapRow(label: "RATING", value: model.phase == .ready ? model.rating.map(String.init) ?? "–" : "", delay: 0.98, highlight: true)
                days
                if let f = store.loop.focus, !f.isUp() { focusCard(f) } else { loopCard; sessionCard }
                coachCard
                recentGames
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Theme.bg)
        .refreshable { await model.load(username: username, speed: speed) }
        .task(id: "\(username)|\(speed)") { await model.load(username: username, speed: speed) }
        .onReceive(store.$games) { model.show($0, username: username, speed: speed) }
        .onChange(of: scene) { _, s in if s == .active { model.show(store.games, username: username, speed: speed) } }   // it may be a new day
        .sheet(isPresented: $showSettings) { SettingsView() }
    }

    private func value(_ n: Int) -> String { model.phase == .ready ? String(n) : "" }

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 5) {
                SectionLabel(text: "LAST 7 DAYS · \(speed.uppercased())")
                Text("Scoreboard").font(Theme.title())
            }
            Spacer()
            Button { showSettings = true } label: {
                Image(systemName: "gearshape").font(.app(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 38, height: 38)
                    .background(Theme.card, in: Circle())
            }
            .accessibilityLabel("Settings")
        }
        .padding(.top, 8).padding(.bottom, 4)
    }

    private func banner(_ text: String) -> some View {
        Text(text).font(.app(size: 14, weight: .medium)).foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12).background(Theme.lossBg, in: RoundedRectangle(cornerRadius: 12))
    }

    private var days: some View {
        HStack(spacing: 5) {
            ForEach(model.days) { d in
                NavigationLink(value: Route.games(day: d.date, speed: speed)) { VStack(spacing: 4) {
                    Text(d.label).font(.app(size: 10, weight: .heavy)).tracking(0.8).foregroundStyle(Theme.muted)
                    Text(d.net.map { $0 > 0 ? "+\($0)" : "\($0)" } ?? "–")
                        .font(.app(size: 17, weight: .bold).monospacedDigit())
                        .foregroundStyle(d.net == nil ? Theme.dim : d.net! > 0 ? Theme.green : d.net! < 0 ? Theme.red : .white)
                        .minimumScaleFactor(0.6).lineLimit(1)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
                .accessibilityElement(children: .combine) }
                .buttonStyle(.plain).allowsHitTesting(d.net != nil).accessibilityHint("Shows that day's games")
            }
        }
        .animation(.easeOut(duration: 0.4).delay(1.3), value: model.days.count)
    }

    private var sessionCard: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(flow.finishedToday && !flow.active ? "Session done" : "Today's session").font(.app(size: 15, weight: .semibold)).foregroundStyle(.white)
                Text(flow.finishedToday && !flow.active ? "Your streak is \(store.streak) day\(store.streak == 1 ? "" : "s")." : flow.describe(store) + ".")
                    .font(.app(size: 12.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            sessionButton
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private var sessionButton: some View {
        Button { if flow.active { flow.open(restart: false) } else { flow.start(store) } } label: {
            Text(flow.active ? "Resume" : flow.finishedToday ? "Again" : "Start").font(.app(size: 15, weight: .bold)).foregroundStyle(.white)
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(Theme.green, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    /// Your focus, with today's session on it.
    private func focusCard(_ f: Loop.Focus) -> some View {
        let done = flow.finishedToday && !flow.active
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                NavigationLink(value: Route.loop) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(f.habit.title).font(.app(size: 15, weight: .semibold)).foregroundStyle(.white)
                        Text(done ? "Day \(f.day()) of \(f.days). Session done." : "Your focus, day \(f.day()) of \(f.days)").font(.app(size: 12.5)).foregroundStyle(Theme.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityHint("Shows your focus")
                sessionButton
            }
            NavigationLink(value: Route.loop) { FocusDays(focus: f) }.buttonStyle(.plain)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
    }

    /// A result to look at, or a leak to work on.
    @ViewBuilder private var loopCard: some View {
        let up = store.loop.focus
        if up != nil || store.leaks != nil {
            NavigationLink(value: Route.loop) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(up != nil ? "Did it work?" : "Your biggest leak").font(.app(size: 15, weight: .semibold)).foregroundStyle(.white)
                        Text(up.map { "\($0.habit.title): the \($0.days) days are up" } ?? store.leaks?.order.first?.leak ?? "").font(.app(size: 12.5)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.app(size: 12, weight: .bold)).foregroundStyle(Theme.amber)
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.amber.opacity(0.6), lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    private var coachCard: some View {
        NavigationLink(value: Route.coach) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Play Stockfish").font(.app(size: 15, weight: .semibold)).foregroundStyle(.white)
                    Text("Every move rated, with better ones shown").font(.app(size: 12.5)).foregroundStyle(Theme.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.app(size: 12, weight: .bold)).foregroundStyle(Theme.dim)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var recentGames: some View {
        if !model.recent.isEmpty {
            HStack {
                SectionLabel(text: "RECENT GAMES")
                Spacer()
                NavigationLink(value: Route.games(day: nil, speed: "")) {
                    HStack(spacing: 4) { Text("All games"); Image(systemName: "chevron.right").font(.app(size: 10, weight: .bold)) }
                        .font(.app(size: 13.5, weight: .bold)).foregroundStyle(Theme.green).padding(.vertical, 6).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 10).padding(.horizontal, 2)
            VStack(spacing: 0) {
                ForEach(Array(model.recent.enumerated()), id: \.element.id) { i, r in
                    if i > 0 { Divider().overlay(Theme.line) }
                    if store.reports[r.id] != nil {
                        NavigationLink(value: Route.report(r.id)) { RecentRow(row: r, unread: store.unread.contains(r.id), status: nil) }
                            .buttonStyle(.plain)
                    } else {
                        RecentRow(row: r, unread: false, status: store.analysing != nil && store.wanted.contains { $0.url == r.id } ? "Analyzing…" : nil)
                    }
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            if let a = store.analysing {
                AnalysisProgress(done: a.done, total: a.total, current: a.current)
            }
        }
    }
}

struct AnalysisProgress: View {
    let done: Int, total: Int, current: Double
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Stockfish is reviewing your games · \(done) of \(total)")
                .font(.app(size: 12.5, weight: .semibold)).foregroundStyle(Theme.muted)
            ProgressView(value: (Double(done) + current) / Double(max(total, 1))).tint(Theme.green)
        }
        .padding(.horizontal, 2).padding(.top, 4)
    }
}

struct RecentRow: View {
    let row: TodayModel.Row
    let unread: Bool
    let status: String?
    var body: some View {
        HStack(spacing: 12) {
            let (letter, fg, bg): (String, Color, Color) = switch row.result {
            case .win: ("W", Theme.green, Theme.winBg)
            case .loss: ("L", Theme.red, Theme.lossBg)
            case .draw: ("D", Theme.muted, Theme.card2)
            }
            Text(letter).font(.app(size: 13, weight: .heavy)).foregroundStyle(fg)
                .frame(width: 28, height: 28).background(bg, in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).font(.app(size: 15, weight: .semibold)).foregroundStyle(.white)
                Text(status.map { row.meta + " · " + $0 } ?? row.meta).font(.app(size: 12.5)).foregroundStyle(Theme.muted)
                if let r = AppStore.shared.reports[row.id], case let why = Why.summary(r), !why.isEmpty {
                    ViewThatFits(in: .horizontal) {     // the opening goes below if there's no room beside the reason
                        Text(why.joined(separator: " · ")).lineLimit(1)
                        VStack(alignment: .leading, spacing: 2) { ForEach(why, id: \.self) { Text($0).lineLimit(1) } }
                    }
                    .font(.app(size: 12.5)).foregroundStyle(Theme.dim)
                }
            }
            Spacer()
            if unread { Circle().fill(Theme.green).frame(width: 8, height: 8).accessibilityLabel("New report") }
            if let d = row.diff {
                Text(d > 0 ? "+\(d)" : "\(d)").font(.app(size: 14, weight: .bold).monospacedDigit())
                    .foregroundStyle(d > 0 ? Theme.green : d < 0 ? Theme.red : Theme.muted)
            }
            if !unread && status == nil && AppStore.shared.reports[row.id] != nil {
                Image(systemName: "chevron.right").font(.app(size: 12, weight: .bold)).foregroundStyle(Theme.dim)
            }
        }
        .contentShape(Rectangle())
        .padding(.horizontal, 14).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

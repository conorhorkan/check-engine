import SwiftUI

struct TodayView: View {
    @AppStorage("username") private var username = ""
    @AppStorage("speed") private var speed = "rapid"
    @StateObject private var model = TodayModel()
    @EnvironmentObject private var store: AppStore
    @State private var showSettings = false
    var startSession: () -> Void = {}

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                header
                if case .failed(let message) = model.phase { banner(message) }
                FlapRow(label: "WON", value: value(model.won), delay: 0.2)
                FlapRow(label: "LOST", value: value(model.lost), delay: 0.46)
                FlapRow(label: "DRAWN", value: value(model.drawn), delay: 0.72)
                FlapRow(label: "RATING", value: model.phase == .ready ? model.rating.map(String.init) ?? "–" : "", delay: 0.98, highlight: true)
                days
                sessionCard
                coachCard
                recentGames
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Theme.bg)
        .refreshable { await model.load(username: username, speed: speed) }
        .task(id: "\(username)|\(speed)") { await model.load(username: username, speed: speed) }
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
                Image(systemName: "gearshape").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 38, height: 38)
                    .background(Theme.card, in: Circle())
            }
            .accessibilityLabel("Settings")
        }
        .padding(.top, 8).padding(.bottom, 4)
    }

    private func banner(_ text: String) -> some View {
        Text(text).font(.system(size: 14, weight: .medium)).foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12).background(Theme.lossBg, in: RoundedRectangle(cornerRadius: 12))
    }

    private var days: some View {
        HStack(spacing: 5) {
            ForEach(model.days) { d in
                VStack(spacing: 4) {
                    Text(d.label).font(.system(size: 10, weight: .heavy)).tracking(0.8).foregroundStyle(Theme.muted)
                    Text(d.net.map { $0 > 0 ? "+\($0)" : "\($0)" } ?? "–")
                        .font(.system(size: 17, weight: .bold).monospacedDigit())
                        .foregroundStyle(d.net == nil ? Theme.dim : d.net! > 0 ? Theme.green : d.net! < 0 ? Theme.red : .white)
                        .minimumScaleFactor(0.6).lineLimit(1)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 8)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
                .accessibilityElement(children: .combine)
            }
        }
        .animation(.easeOut(duration: 0.4).delay(1.3), value: model.days.count)
    }

    private var sessionCard: some View {
        HStack(spacing: 12) {
            Text(model.session).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: startSession) {
                Text("Start").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .background(Theme.green, in: RoundedRectangle(cornerRadius: 10))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private var coachCard: some View {
        NavigationLink(value: Route.coach) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Play Stockfish").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    Text("Every move rated, with better ones shown").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.dim)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var recentGames: some View {
        if !model.recent.isEmpty {
            SectionLabel(text: "RECENT GAMES").padding(.top, 14).padding(.leading, 2)
            VStack(spacing: 0) {
                ForEach(Array(model.recent.enumerated()), id: \.element.id) { i, r in
                    if i > 0 { Divider().overlay(Theme.line) }
                    if store.reports[r.id] != nil {
                        NavigationLink(value: Route.report(r.id)) { RecentRow(row: r, unread: store.unread.contains(r.id), status: nil) }
                            .buttonStyle(.plain)
                    } else {
                        RecentRow(row: r, unread: false, status: store.analysing != nil && store.wanted.contains { $0.url == r.id } ? "Analysing…" : nil)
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
                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.muted)
            ProgressView(value: (Double(done) + current) / Double(max(total, 1))).tint(Theme.green)
        }
        .padding(.horizontal, 2).padding(.top, 4)
    }
}

private struct RecentRow: View {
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
            Text(letter).font(.system(size: 13, weight: .heavy)).foregroundStyle(fg)
                .frame(width: 28, height: 28).background(bg, in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(row.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                Text(status.map { row.meta + " · " + $0 } ?? row.meta).font(.system(size: 12.5)).foregroundStyle(Theme.muted)
            }
            Spacer()
            if unread { Circle().fill(Theme.green).frame(width: 8, height: 8).accessibilityLabel("New report") }
            if let d = row.diff {
                Text(d > 0 ? "+\(d)" : "\(d)").font(.system(size: 14, weight: .bold).monospacedDigit())
                    .foregroundStyle(d > 0 ? Theme.green : d < 0 ? Theme.red : Theme.muted)
            }
            if !unread && status == nil && AppStore.shared.reports[row.id] != nil {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.dim)
            }
        }
        .contentShape(Rectangle())
        .padding(.horizontal, 14).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

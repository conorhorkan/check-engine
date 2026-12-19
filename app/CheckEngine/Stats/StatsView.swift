import SwiftUI
import Charts

/// Now → goal numbers computed from your reviewed games of one speed.
struct Goals {
    struct Metric { let now: Double; let goal: Double }
    let speed: String
    let games: Int
    let rating: Int?
    let target: Int?
    let blunders: Metric      // per game
    let clock: Metric         // % of time used
    let lostFromBetter: Metric // % of games where you were better (+1.5) and didn't win

    var provisional: Bool { games < 10 }

    @MainActor static func current(_ store: AppStore) -> Goals? { make(store, speed: store.goalSpeed) }

    @MainActor static func make(_ store: AppStore, speed: String) -> Goals? {
        let rs = store.reports.values.filter { $0.timeClass == speed }.sorted { $0.ended < $1.ended }.suffix(25)
        let rating = store.games.last { $0.time_class == speed && ($0.rated ?? false) }.map { $0.side(of: store.username).me.rating }
        guard !rs.isEmpty else { return nil }
        let b = Double(rs.map(\.blunders).reduce(0, +)) / Double(rs.count)
        let clocks = rs.compactMap(\.clockUsed)
        let c = clocks.isEmpty ? 0 : clocks.reduce(0, +) / Double(clocks.count) * 100
        let better = rs.filter { r in r.moves.contains { (r.playedWhite ? $0.after : -$0.after) >= 150 } }
        let l = better.isEmpty ? 0 : Double(better.filter(\.lostFromBetter).count) / Double(better.count) * 100
        var target = rating.map { ($0 / 100 + 1) * 100 }
        if let t = target, let r = rating, t - r < 20 { target = t + 100 }
        return Goals(speed: speed, games: rs.count, rating: rating, target: target,
                     blunders: .init(now: b, goal: max(0.5, (b * 0.6 * 10).rounded() / 10)),
                     clock: .init(now: c, goal: min(max(c + 20, 50), 75).rounded()),
                     lostFromBetter: .init(now: l, goal: (l * 0.5).rounded()))
    }
}

/// S-mid A: rating chart card + now→goal rows, per speed.
struct StatsView: View {
    @EnvironmentObject private var store: AppStore
    @State private var speed = AppStore.shared.goalSpeed

    struct Point: Identifiable { let id: Int; let month: Date; let rating: Int }

    private var points: [Point] {
        let cal = Calendar.current
        var byMonth: [Date: Int] = [:]
        for g in store.games where g.time_class == speed && (g.rated ?? false) {
            let m = cal.date(from: cal.dateComponents([.year, .month], from: g.ended))!
            byMonth[m] = g.side(of: store.username).me.rating
        }
        return byMonth.keys.sorted().suffix(12).enumerated().map { Point(id: $0.offset, month: $0.element, rating: byMonth[$0.element]!) }
    }

    var body: some View {
        let g = Goals.make(store, speed: speed)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .bottom) {
                    VStack(alignment: .leading, spacing: 5) {
                        SectionLabel(text: "ROAD TO \(g?.target.map(String.init) ?? "–")")
                        Text("Stats").font(Theme.title())
                    }
                    Spacer()
                }
                .padding(.top, 8)
                Picker("Speed", selection: $speed) {
                    Text("Rapid").tag("rapid"); Text("Blitz").tag("blitz"); Text("Bullet").tag("bullet")
                }
                .pickerStyle(.segmented)
                chart(g)
                if let g {
                    Card {
                        HStack {
                            SectionLabel(text: "NOW → GOAL")
                            Spacer()
                            if g.provisional { Text("PROVISIONAL").font(.system(size: 10, weight: .heavy)).foregroundStyle(Theme.amber) }
                        }
                        row("Blunders a game", now: String(format: "%.1f", g.blunders.now), goal: String(format: "%.1f", g.blunders.goal),
                            progress: g.blunders.now <= g.blunders.goal ? 1 : g.blunders.goal / max(g.blunders.now, 0.1), good: g.blunders.now <= g.blunders.goal)
                        row("Clock used", now: "\(Int(g.clock.now.rounded()))%", goal: "\(Int(g.clock.goal))%",
                            progress: min(1, g.clock.now / max(g.clock.goal, 1)), good: g.clock.now >= g.clock.goal)
                        row("Lost from better", now: "\(Int(g.lostFromBetter.now.rounded()))%", goal: "\(Int(g.lostFromBetter.goal))%",
                            progress: g.lostFromBetter.now <= g.lostFromBetter.goal ? 1 : g.lostFromBetter.goal / max(g.lostFromBetter.now, 1), good: g.lostFromBetter.now <= g.lostFromBetter.goal)
                        Text(advice(g)).font(.system(size: 13.5)).foregroundStyle(Theme.muted).padding(.top, 2)
                    }
                    Text("From your last \(g.games) reviewed \(speed) games. Blunder = a move that drops your winning chances by 15% or more. Clock used = share of your time spent by your last move. Lost from better = games where you were up 1.5 and didn't win.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                } else {
                    Card {
                        Text("No reviewed \(speed) games yet").font(Theme.title(20))
                        Text(speed == store.goalSpeed || store.puzzleSpeeds.contains(speed)
                             ? "Goals appear once Stockfish has reviewed some of your \(speed) games."
                             : "Check Engine reviews \(store.puzzleSpeeds.replacingOccurrences(of: ",", with: " and ")) games. Change which speeds count in Settings.")
                            .font(.system(size: 14)).foregroundStyle(Theme.muted)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
        }
        .background(Theme.bg)
    }

    private func chart(_ g: Goals?) -> some View {
        Card {
            HStack(alignment: .firstTextBaseline) {
                Text(g?.rating.map(String.init) ?? points.last.map { String($0.rating) } ?? "–").font(.system(size: 34, weight: .bold).monospacedDigit()).foregroundStyle(.white)
                if let first = points.first, let last = points.last, points.count > 1 {
                    let d = last.rating - first.rating
                    Text(d >= 0 ? "+\(d)" : "\(d)").font(.system(size: 15, weight: .bold)).foregroundStyle(d >= 0 ? Theme.green : Theme.red)
                    Text("in \(points.count) months").font(.system(size: 13)).foregroundStyle(Theme.dim)
                }
                Spacer()
            }
            if points.count > 1 {
                Chart {
                    ForEach(points) { p in
                        LineMark(x: .value("Month", p.month), y: .value("Rating", p.rating)).foregroundStyle(Theme.green).interpolationMethod(.monotone)
                        PointMark(x: .value("Month", p.month), y: .value("Rating", p.rating)).foregroundStyle(Theme.green).symbolSize(22)
                    }
                    if let t = g?.target {
                        RuleMark(y: .value("Goal", t)).foregroundStyle(Theme.amber.opacity(0.8)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .annotation(position: .top, alignment: .leading) { Text(String(t)).font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.amber) }
                    }
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .chartXAxis { AxisMarks(values: .stride(by: .month, count: 2)) { _ in AxisValueLabel(format: .dateTime.month(.narrow)).foregroundStyle(Theme.dim) } }
                .chartYAxis { AxisMarks(position: .trailing) { _ in AxisGridLine().foregroundStyle(Theme.line); AxisValueLabel().foregroundStyle(Theme.dim) } }
                .frame(height: 170)
                .accessibilityLabel("Month-end \(speed) rating over the last \(points.count) months")
            } else {
                Text("Your month-end ratings appear here once you've played across two months.").font(.system(size: 13)).foregroundStyle(Theme.dim)
            }
        }
    }

    private func row(_ name: String, now: String, goal: String, progress: Double, good: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                Spacer()
                Text(now).font(.system(size: 16, weight: .bold).monospacedDigit()).foregroundStyle(good ? Theme.green : .white)
                Image(systemName: "arrow.right").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.dim)
                Text(goal).font(.system(size: 16, weight: .bold).monospacedDigit()).foregroundStyle(Theme.amber)
            }
            ProgressView(value: max(0, min(1, progress))).tint(good ? Theme.green : Theme.amber)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func advice(_ g: Goals) -> String {
        let gaps = [
            (g.blunders.now - g.blunders.goal) / max(g.blunders.goal, 0.1),
            (g.clock.goal - g.clock.now) / max(g.clock.goal, 1),
            (g.lostFromBetter.now - g.lostFromBetter.goal) / max(g.lostFromBetter.goal, 1),
        ]
        switch gaps.firstIndex(of: gaps.max()!)! {
        case 0: return "Biggest lever: blunders. Your daily puzzles come from exactly these moves."
        case 1: return "Biggest lever: you finish with lots of time left. Spend it on the moves that matter: checks, captures, threats."
        default: return "Biggest lever: converting. When you're ahead, trade pieces and take the safe win."
        }
    }
}

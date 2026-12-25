import SwiftUI
import Charts

/// Goals that stay where they are until you reach them. A week later the next one is set from how you play by then.
struct GoalTargets: Codable, Equatable {
    struct Target: Codable, Equatable { var goal: Double; var reached: Date? = nil }
    var blunders: Target
    var clock: Target
    var lostFromBetter: Target
    var rating: Int?

    static func blunders(from now: Double) -> Double { max(0.5, (now * 0.6 * 10).rounded() / 10) }
    static func clock(from now: Double) -> Double { min(max(now + 20, 50), 75).rounded() }
    static func lost(from now: Double) -> Double { (now * 0.5).rounded() }
    /// The next round hundred, or the one after if that's less than 20 points away.
    static func rating(from now: Int) -> Int { let t = (now / 100 + 1) * 100; return t - now < 20 ? t + 100 : t }

    func settled(_ g: Goals, now: Date) -> GoalTargets {
        func step(_ t: Target, met: Bool, next: Double) -> Target {
            guard met else { return Target(goal: t.goal) }
            guard let since = t.reached else { return Target(goal: t.goal, reached: now) }
            return now.timeIntervalSince(since) >= 7 * 86400 && next != t.goal ? Target(goal: next) : t
        }
        var n = self
        n.blunders = step(blunders, met: g.blunders.now <= blunders.goal, next: min(blunders.goal, Self.blunders(from: g.blunders.now)))
        n.clock = step(clock, met: g.clock.now >= clock.goal, next: max(clock.goal, Self.clock(from: g.clock.now)))
        n.lostFromBetter = step(lostFromBetter, met: g.lostFromBetter.now <= lostFromBetter.goal, next: min(lostFromBetter.goal, Self.lost(from: g.lostFromBetter.now)))
        if let r = g.rating { n.rating = rating.map { r >= $0 ? Self.rating(from: r) : $0 } ?? Self.rating(from: r) }
        return n
    }
}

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
    var targets: GoalTargets { GoalTargets(blunders: .init(goal: blunders.goal), clock: .init(goal: clock.goal), lostFromBetter: .init(goal: lostFromBetter.goal), rating: target) }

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
        let set = store.goalTargets[speed]   // until there are 10 games, goals follow the average
        return Goals(speed: speed, games: rs.count, rating: rating, target: set?.rating ?? rating.map(GoalTargets.rating(from:)),
                     blunders: .init(now: b, goal: set?.blunders.goal ?? GoalTargets.blunders(from: b)),
                     clock: .init(now: c, goal: set?.clock.goal ?? GoalTargets.clock(from: c)),
                     lostFromBetter: .init(now: l, goal: set?.lostFromBetter.goal ?? GoalTargets.lost(from: l)))
    }
}

/// S-mid A: rating chart card + now→goal rows, per speed.
struct StatsView: View {
    @Environment(\.dynamicTypeSize) private var type
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: Router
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
                            if g.provisional { Text("PROVISIONAL").font(.app(size: 10, weight: .heavy)).foregroundStyle(Theme.amber) }
                        }
                        row("Blunders a game", now: String(format: "%.1f", g.blunders.now), goal: String(format: "%.1f", g.blunders.goal),
                            progress: g.blunders.now <= g.blunders.goal ? 1 : g.blunders.goal / max(g.blunders.now, 0.1), good: g.blunders.now <= g.blunders.goal)
                        row("Clock used", now: "\(Int(g.clock.now.rounded()))%", goal: "\(Int(g.clock.goal))%",
                            progress: min(1, g.clock.now / max(g.clock.goal, 1)), good: g.clock.now >= g.clock.goal)
                        row("Lost from better", now: "\(Int(g.lostFromBetter.now.rounded()))%", goal: "\(Int(g.lostFromBetter.goal))%",
                            progress: g.lostFromBetter.now <= g.lostFromBetter.goal ? 1 : g.lostFromBetter.goal / max(g.lostFromBetter.now, 1), good: g.lostFromBetter.now <= g.lostFromBetter.goal)
                        Text(advice(g)).font(.app(size: 13.5)).foregroundStyle(Theme.muted).padding(.top, 2)
                    }
                    Text("From your last \(g.games) reviewed \(speed) games. Blunder = a move that drops your winning chances by 15% or more. Clock used = share of your time spent by your last move. Lost from better = games where you were up 1.5 and didn't win.")
                        .font(.app(size: 12)).foregroundStyle(Theme.dim)
                    whereItSlips
                    whatYouMiss
                } else {
                    Card {
                        Text("No reviewed \(speed) games yet").font(Theme.title(20))
                        Text(speed == store.goalSpeed || store.puzzleSpeeds.contains(speed)
                             ? "Goals appear once Stockfish has reviewed some of your \(speed) games."
                             : "Check Engine reviews \(store.puzzleSpeeds.replacingOccurrences(of: ",", with: " and ")) games. Change which speeds count in Settings.")
                            .font(.app(size: 14)).foregroundStyle(Theme.muted)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
        }
        .background(Theme.bg)
    }

    /// One chart, one takeaway: mistakes in each part of the game.
    @ViewBuilder private var whereItSlips: some View {
        let p = Phases(store.reports.values.filter { $0.timeClass == speed })
        if let worst = p.worst {
            Card {
                SectionLabel(text: "WHERE YOU SLIP")
                Chart(p.phases) { x in
                    BarMark(x: .value("Moves", x.name), y: .value("Mistakes per 100 moves", x.rate), width: .ratio(0.55))
                        .foregroundStyle(x == worst ? Theme.amber : Theme.card2).cornerRadius(5)
                        .annotation(position: .top) {
                            Text(x.moves == 0 ? "–" : "\(Int(x.rate.rounded()))").font(.app(size: 13, weight: .bold).monospacedDigit()).foregroundStyle(x == worst ? Theme.amber : Theme.muted)
                        }
                }
                .chartYAxis(.hidden)
                .chartXAxis { AxisMarks { _ in AxisValueLabel().font(.system(size: AppFont.scaled(12, type))).foregroundStyle(Theme.muted) } }
                .frame(height: 130)
                .accessibilityLabel("Mistakes per 100 moves by part of the game")
                Text(p.takeaway).font(.app(size: 13.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                Text("Mistakes and blunders per 100 of your moves, by move number, in \(p.games) reviewed games.").font(.app(size: 12)).foregroundStyle(Theme.dim)
            }
        }
    }

    /// The kinds of move you miss most, each a tap from its puzzles.
    @ViewBuilder private var whatYouMiss: some View {
        let gifts = store.giftCount
        let rows = (gifts > 0 ? [(name: Tactics.punish, count: gifts)] : []) + store.themeCounts.filter { !["Better square", "Pawn move"].contains($0.name) }.prefix(4)   // too vague to act on
        if !rows.isEmpty {
            Card {
                SectionLabel(text: "WHAT YOU MISS MOST")
                ForEach(rows, id: \.name) { r in
                    Button { router.puzzlesPath = []; router.puzzleTheme = r.name; router.tab = .puzzles } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(r.name).font(.app(size: 15, weight: .semibold)).foregroundStyle(.white)
                                if r.name == Tactics.punish { Text("They went wrong and you let them off").font(.app(size: 12.5)).foregroundStyle(Theme.muted) }
                            }
                            Spacer()
                            Text("\(r.count) puzzle\(r.count == 1 ? "" : "s")").font(.app(size: 13.5).monospacedDigit()).foregroundStyle(Theme.muted)
                            Image(systemName: "chevron.right").font(.app(size: 11, weight: .bold)).foregroundStyle(Theme.dim)
                        }
                        .padding(.vertical, 5).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Text("From all your reviewed games.").font(.app(size: 12)).foregroundStyle(Theme.dim)
            }
        }
    }

    private func chart(_ g: Goals?) -> some View {
        Card {
            HStack(alignment: .firstTextBaseline) {
                Text(g?.rating.map(String.init) ?? points.last.map { String($0.rating) } ?? "–").font(.app(size: 34, weight: .bold).monospacedDigit()).foregroundStyle(.white)
                if let first = points.first, let last = points.last, points.count > 1 {
                    let d = last.rating - first.rating
                    Text(d >= 0 ? "+\(d)" : "\(d)").font(.app(size: 15, weight: .bold)).foregroundStyle(d >= 0 ? Theme.green : Theme.red)
                    Text("in \(points.count) months").font(.app(size: 13)).foregroundStyle(Theme.dim)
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
                            .annotation(position: .top, alignment: .leading) { Text(String(t)).font(.app(size: 11, weight: .bold)).foregroundStyle(Theme.amber) }
                    }
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .chartXAxis { AxisMarks(values: .stride(by: .month, count: 2)) { _ in AxisValueLabel(format: .dateTime.month(.narrow)).foregroundStyle(Theme.dim) } }
                .chartYAxis { AxisMarks(position: .trailing) { _ in AxisGridLine().foregroundStyle(Theme.line); AxisValueLabel().foregroundStyle(Theme.dim) } }
                .frame(height: 170)
                .accessibilityLabel("Month-end \(speed) rating over the last \(points.count) months")
            } else {
                Text("Your month-end ratings appear here once you've played across two months.").font(.app(size: 13)).foregroundStyle(Theme.dim)
            }
        }
    }

    private func row(_ name: String, now: String, goal: String, progress: Double, good: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(name).font(.app(size: 15, weight: .semibold)).foregroundStyle(.white)
                Spacer()
                Text(now).font(.app(size: 16, weight: .bold).monospacedDigit()).foregroundStyle(good ? Theme.green : .white)
                Image(systemName: "arrow.right").font(.app(size: 11, weight: .bold)).foregroundStyle(Theme.dim)
                Text(goal).font(.app(size: 16, weight: .bold).monospacedDigit()).foregroundStyle(Theme.amber)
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
        if gaps.max()! <= 0 { return "You've reached all three. New goals are set a week after you reach one." }
        switch gaps.firstIndex(of: gaps.max()!)! {
        case 0: return "Biggest lever: blunders. Your daily puzzles come from exactly these moves."
        case 1: return "Biggest lever: you finish with lots of time left. Spend it on the moves that matter: checks, captures, threats."
        default: return "Biggest lever: converting. When you're ahead, trade pieces and take the safe win."
        }
    }
}

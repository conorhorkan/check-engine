import SwiftUI

/// "Critical or Not?": positions from your games, without saying whether anything is there.
struct CriticalSpot: Identifiable, Equatable {
    let id: String               // game#ply, like a puzzle
    let game: String
    let ply: Int
    let accept: [String]         // the moves that count as right; empty when it's a quiet position
    var critical: Bool { !accept.isEmpty }
}

struct CriticalLog: Codable, Equatable {
    var seen: [String] = []              // oldest first
    var quiet: [String: Bool] = [:]      // positions Stockfish checked: do several moves really do?
    var last: String? = nil              // how the last round went, e.g. "2/3"
}

/// One round. Stopping costs clock, so you can't do it every time.
struct CriticalRound {
    static let size = 6, clock = 180, fast = 5, stop = 40
    var spots: [CriticalSpot]
    var index = 0
    var left = CriticalRound.clock
    var calls: [Bool] = []       // was each decision right?
    var found = 0

    var spot: CriticalSpot? { spots.indices.contains(index) ? spots[index] : nil }
    var flagged: Bool { left <= 0 }
    var over: Bool { spot == nil || (flagged && calls.count <= index) }
    var criticals: Int { spots.filter(\.critical).count }
    var caught: Int { zip(spots, calls).filter { $0.critical && $1 }.count }
    var wasted: Int { zip(spots, calls).filter { !$0.critical && !$1 }.count }

    mutating func decide(stop: Bool) {
        guard let s = spot, calls.count == index else { return }
        left -= stop ? Self.stop : Self.fast
        if left < 0 { left = 0; return }     // the flag fell while you were thinking
        calls.append(stop == s.critical)
    }

    /// Two to four critical ones, so you can't count them. Positions you haven't seen come first.
    static func make(critical: [CriticalSpot], quiet: [CriticalSpot], seen: [String], count: Int = Int.random(in: 2...4)) -> [CriticalSpot] {
        let age = Dictionary(seen.enumerated().map { ($1, $0) }, uniquingKeysWith: { max($0, $1) })
        func fresh(_ s: [CriticalSpot]) -> [CriticalSpot] { s.shuffled().sorted { age[$0.id] ?? -1 < age[$1.id] ?? -1 } }
        let c = min(max(count, size - quiet.count), critical.count), q = min(size - c, quiet.count)
        guard c > 0, q > 0, c + q >= 4 else { return [] }
        return (fresh(critical).prefix(c) + fresh(quiet).prefix(q)).shuffled()
    }
}

extension GameReport {
    /// Your moves where one move was clearly best: a find, or a mistake that wasn't down to time trouble.
    func isCritical(_ i: Int) -> Bool {
        let m = moves[i]
        return m.mine && !m.altClose && [.great, .mistake, .blunder].contains(m.category) && (m.clock ?? 99) >= 10
    }
    /// Seconds you spent on a move. Nil for your first, or without a clock.
    func seconds(at ply: Int, increment: Double) -> Int? {
        guard moves.indices.contains(ply), let now = moves[ply].clock, let before = moves[..<ply].last(where: \.mine)?.clock else { return nil }
        return max(0, Int((before - now + increment).rounded()))
    }
}

extension AppStore {
    private var puzzleReports: [GameReport] {
        let s = Set(puzzleSpeeds.split(separator: ",").map(String.init))
        return reports.values.filter { s.contains($0.timeClass) }
    }
    var criticalSpots: [CriticalSpot] {
        var out: [CriticalSpot] = []
        for r in puzzleReports {
            for i in r.moves.indices where r.isCritical(i) {
                let m = r.moves[i], id = "\(r.id)#\(i)"
                // Taking back what they just moved isn't a decision.
                if i > 0, m.best.dropFirst(2).prefix(2) == r.moves[i - 1].uci.dropFirst(2).prefix(2) { continue }
                if m.category == .great { out.append(.init(id: id, game: r.id, ply: i, accept: [m.best])) }
                else if let l = cards[id]?.line, !l.skip, let a = l.accept.first { out.append(.init(id: id, game: r.id, ply: i, accept: a)) }
            }
        }
        return out
    }
    /// Level middlegame moves where the top two were as good as each other. Stockfish still has to check there were more.
    private var maybeQuiet: [CriticalSpot] {
        puzzleReports.flatMap { r in
            r.moves.indices.filter { i in
                let m = r.moves[i]
                return i >= 16 && m.mine && m.altClose && m.category != .book && r.drop(at: i) < 2 && abs(m.before) <= 250
            }
            .map { CriticalSpot(id: "\(r.id)#\($0)", game: r.id, ply: $0, accept: []) }
        }
    }
    var quietSpots: [CriticalSpot] { maybeQuiet.filter { critical.quiet[$0.id] == true } }
    var hasCritical: Bool { reports.count >= 5 && cards.values.lazy.filter { $0.kind == .move && $0.line?.skip == false }.prefix(2).count == 2 }

    /// Checks positions until there are `want` where at least four moves are about equally good.
    func prepareQuiet(want: Int, urgent: Bool = false) async {
        let user = username
        var have = quietSpots.count
        guard have < want else { return }
        for s in maybeQuiet.filter({ critical.quiet[$0.id] == nil }).shuffled() {
            guard have < want, username == user, !Task.isCancelled, let r = reports[s.game] else { break }
            let p = r.position(before: s.ply)
            var ok = false
            if !p.inCheck {
                let l = await Stockfish.shared.search(fen: p.fen, depth: 12, multiPV: 4, urgent: urgent).lines
                ok = l.count == 4 && WinChance.of(l[0].score) - WinChance.of(l[3].score) < 4
            }
            guard username == user else { return }
            critical.quiet[s.id] = ok
            if ok { have += 1 }
        }
        save()
    }
    func increment(of game: String) -> Double {
        games.last { $0.url == game }?.time_control?.split(separator: "+").dropFirst().first.flatMap { Double($0) } ?? 0
    }
}

struct CriticalView: View {
    @EnvironmentObject private var store: AppStore
    @State private var round: CriticalRound?
    @State private var phase: Phase = .ask
    @State private var preparing = true
    @State private var board: Position = .start
    @State private var last: Move?
    @State private var marks: [Square: Color] = [:]
    @State private var gotIt = false         // found the move after stopping

    enum Phase { case ask, find, told, over }

    var body: some View {
        VStack(spacing: 10) {
            if let g = round, phase == .over { summary(g) }
            else if let g = round, let s = g.spot, let r = store.reports[s.game] { question(g, s, r) }
            else { waiting }
        }
        .background(Theme.bg)
        .toolbar(.hidden, for: .navigationBar)
        .task { if round == nil { await deal() } }
    }

    @ViewBuilder private var waiting: some View {
        ScreenHeader(label: "FROM YOUR GAMES", title: "Critical or Not?").padding(.horizontal, 16)
        Card {
            if preparing {
                Text("Picking positions").font(Theme.title(22))
                Text("Stockfish is checking which moments really mattered.").font(.app(size: 15)).foregroundStyle(Theme.muted)
                ProgressView().tint(Theme.green)
            } else {
                Text("Not enough positions yet").font(Theme.title(22))
                Text("This needs a few more reviewed games. Come back once Stockfish has been through them.").font(.app(size: 15)).foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, 16)
        Spacer()
    }

    // MARK: a position

    @ViewBuilder private func question(_ g: CriticalRound, _ s: CriticalSpot, _ r: GameReport) -> some View {
        HStack(alignment: .bottom) {
            ScreenHeader(label: "POSITION \(g.index + 1) OF \(g.spots.count)", title: phase == .find ? "Find the move" : "Critical or Not?")
            Text(String(format: "%d:%02d", g.left / 60, g.left % 60)).font(.app(size: 20, weight: .bold).monospacedDigit())
                .foregroundStyle(g.left < CriticalRound.stop ? .white : .black).padding(.horizontal, 10).padding(.vertical, 5)
                .background(g.left < CriticalRound.stop ? Theme.red : .white, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("Clock: \(g.left) seconds")
        }
        .padding(.horizontal, 16)
        HStack(spacing: 6) {
            ForEach(g.spots.indices, id: \.self) { i in
                Capsule().fill(i < g.calls.count ? (g.calls[i] ? Theme.green : Theme.red) : i == g.index ? Theme.amber : Theme.card2).frame(height: 5)
            }
        }
        .padding(.horizontal, 16).accessibilityHidden(true)
        BoardView(position: board, lastMove: last, flipped: !r.playedWhite, movable: phase == .find, marks: marks) { m in answer(m, s) }
        VStack(alignment: .leading, spacing: 4) {
            let (head, color, more) = words(g, s, r)
            Text(head).font(.app(size: 17, weight: .semibold)).foregroundStyle(color)
            if !more.isEmpty { Text(more).font(.app(size: 14)).foregroundStyle(Theme.muted) }
        }
        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
        Spacer(minLength: 4)
        Group {
            switch phase {
            case .ask:
                HStack(spacing: 10) {
                    choice("Play fast", CriticalRound.fast, Theme.card2, .white) { decide(stop: false) }
                    choice("Stop and think", CriticalRound.stop, Theme.amber, .black) { decide(stop: true) }
                }
            case .find: Button("Show me") { tell(s) }.buttonStyle(SecondaryStyle())
            case .told, .over: PrimaryButton(title: g.index + 1 < g.spots.count && !g.flagged ? "Next" : "See how you did") { next() }
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 10)
    }

    private func choice(_ title: String, _ cost: Int, _ bg: Color, _ ink: Color, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            VStack(spacing: 2) {
                Text(title).font(.app(size: 16, weight: .bold))
                Text("costs \(cost) seconds").font(.app(size: 12.5)).opacity(0.8)
            }
            .foregroundStyle(ink).frame(maxWidth: .infinity).padding(.vertical, 11).background(bg, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    private func words(_ g: CriticalRound, _ s: CriticalSpot, _ r: GameReport) -> (String, Color, String) {
        let m = r.moves[s.ply]
        switch phase {
        case .ask: return ("You're \(r.playedWhite ? "White" : "Black"). What do you do?", .white, "")
        case .find: return ("Good stop. Something is there.", Theme.green, "Play the move.")
        case .told, .over:
            let right = g.calls.last == true
            let time = r.seconds(at: s.ply, increment: store.increment(of: r.id)).map { " in \($0) second\($0 == 1 ? "" : "s")" } ?? ""
            guard s.critical else {
                return (right ? "Right, nothing at stake." : "No need to stop.", right ? Theme.green : Theme.amber,
                        "At least four moves were about as good here. You played \(m.san)\(time).")
            }
            let best = Move(uci: s.accept[0]).map { r.position(before: s.ply).san($0) } ?? m.bestSan
            let head = !right ? "That one was critical: \(best)." : gotIt ? "\(best). That's it." : "Right to stop, but the move was \(best)."
            if m.category == .great { return (head, gotIt ? Theme.green : Theme.amber, "You found it in the game\(time).") }
            let sign = r.playedWhite ? 1 : -1
            return (head, gotIt ? Theme.green : Theme.amber,
                    "In the game you played \(m.san)\(time). Your winning chances went from \(Int(WinChance.of(sign * m.before).rounded()))% to \(Int(WinChance.of(sign * m.after).rounded()))%.")
        }
    }

    // MARK: the round

    private func deal() async {
        preparing = true; defer { preparing = false }
        await store.prepareQuiet(want: 4, urgent: true)
        guard !Task.isCancelled else { return }
        let spots = CriticalRound.make(critical: store.criticalSpots, quiet: store.quietSpots, seen: store.critical.seen)
        round = spots.isEmpty ? nil : CriticalRound(spots: spots)
        show()
    }
    private func show() {
        phase = .ask; marks = [:]; gotIt = false
        guard let s = round?.spot, let r = store.reports[s.game] else { return }
        board = r.position(before: s.ply)
        last = s.ply > 0 ? Move(uci: r.moves[s.ply - 1].uci) : nil
    }
    private func decide(stop: Bool) {
        guard let s = round?.spot else { return }
        round?.decide(stop: stop)
        store.critical.seen = Array((store.critical.seen.filter { $0 != s.id } + [s.id]).suffix(200))
        if round?.over == true { finish(); return }
        if stop && s.critical { phase = .find } else { tell(s) }
    }
    private func answer(_ m: Move, _ s: CriticalSpot) {
        guard phase == .find else { return }
        let queen = Move(from: m.from, to: m.to, promo: .queen)
        let mv = board.isLegal(m) ? m : queen
        guard board.isLegal(mv) else { return }
        let after = board.played(mv)
        if s.accept.contains(mv.uci) || after.isCheckmate { gotIt = true; round?.found += 1; board = after; last = mv }
        tell(s)
    }
    private func tell(_ s: CriticalSpot) {
        phase = .told
        if !gotIt, let u = s.accept.first, let b = Move(uci: u) { marks = [b.from: Theme.green.opacity(0.6), b.to: Theme.green.opacity(0.6)] }
    }
    private func next() {
        guard let g = round else { return }
        if g.index + 1 >= g.spots.count || g.flagged { finish(); return }
        round?.index += 1; show()
    }
    private func finish() {
        phase = .over
        if let g = round { store.critical.last = "\(g.caught)/\(g.criticals)" }
        store.save(); store.markTrained(); SessionFlow.shared.finished(.critical)
    }

    @ViewBuilder private func summary(_ g: CriticalRound) -> some View {
        let ranOut = g.calls.count < g.spots.count
        ScreenHeader(label: "CRITICAL OR NOT?", title: ranOut ? "You ran out of clock" : g.caught == g.criticals ? "You caught them all" : g.caught > 0 ? "You caught some" : "You played through them")
            .padding(.horizontal, 16)
        Flaps(text: "\(g.caught)/\(g.criticals)", size: 52).padding(.top, 28)
        Text("critical moments caught").font(.app(size: 13.5, weight: .semibold)).foregroundStyle(Theme.muted).padding(.bottom, 16)
        VStack(alignment: .leading, spacing: 8) {
            Text("You found \(g.found == 0 ? "no best moves" : g.found == 1 ? "one best move" : "\(g.found) best moves") and \(g.wasted == 0 ? "never stopped for nothing" : "stopped for nothing \(g.wasted == 1 ? "once" : "\(g.wasted) times")").").font(.app(size: 17, weight: .semibold)).foregroundStyle(.white)
            Text(ranOut || g.wasted > g.criticals - g.caught ? "Save your stops for checks, captures and threats."
                 : g.caught == g.criticals ? "Now do it in a real game." : "Before a quick move, ask one thing: what did their last move threaten?")
                .font(.app(size: 15)).foregroundStyle(Theme.muted)
        }
        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
        Spacer()
        Button("Play again") { round = nil; Task { await deal() } }.buttonStyle(SecondaryStyle(primary: !SessionFlow.shared.active)).padding(.horizontal, 16).padding(.bottom, 10)
    }
}

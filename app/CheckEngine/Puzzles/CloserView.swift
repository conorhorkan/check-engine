import SwiftUI

/// The ladder: ten winning positions of yours to convert, against opponents that get stronger. A loss drops you one rung.
struct Closer: Codable, Equatable {
    static let rungs = 10
    /// Below this there's nothing left to convert.
    static let lostAt = -300

    var base = 0                 // the rating on rung 1, fixed when the ladder starts; 0 before that
    var rung = 1                 // the one you're on; past `rungs` once all ten are converted
    var current: String? = nil   // the position being played (a finish card)
    var moves: [String] = []     // the game so far, so leaving isn't a way out of a loss
    var recent: [String] = []    // positions played lately, newest last

    var done: Bool { rung > Self.rungs }
    func elo(_ rung: Int) -> Int { base + (rung - 1) * 100 }
    /// Rung 1 is about 600 below you and rung 10 about 300 above.
    static func base(rating: Int) -> Int { max(400, Int((Double(rating) / 100).rounded()) * 100 - 600) }

    mutating func finish(won: Bool) {
        if let c = current { recent = Array((recent.filter { $0 != c } + [c]).suffix(Self.rungs)) }
        current = nil; moves = []
        rung = won ? rung + 1 : max(1, rung - 1)
    }
    /// After all ten: again, and at least 100 points tougher.
    mutating func startOver(rating: Int) { base = max(Self.base(rating: rating), base + 100); rung = 1; current = nil; moves = [] }

    /// Bigger leads low on the ladder, thinner ones near the top. Skips the positions you've just played.
    static func pick(rung: Int, from pool: [(id: String, lead: Int)], recent: [String]) -> String? {
        let sorted = pool.sorted { ($1.lead, $0.id) < ($0.lead, $1.id) }
        guard !sorted.isEmpty else { return nil }
        let ideal = Double(min(rung, rungs) - 1) / Double(rungs - 1) * Double(sorted.count - 1)
        let skip = Set(recent.suffix(sorted.count / 2))
        return sorted.enumerated().filter { !skip.contains($0.element.id) }
            .min { abs(Double($0.offset) - ideal) < abs(Double($1.offset) - ideal) }?.element.id
    }
}

extension AppStore {
    /// Won positions that got away, with your lead in centipawns.
    var closerPool: [(id: String, lead: Int)] {
        cards.values.compactMap { c in
            guard c.kind == .finish, let r = reports[c.game], r.moves.indices.contains(c.ply) else { return nil }
            return (c.id, (r.playedWhite ? 1 : -1) * r.moves[c.ply].before)
        }
    }
    var ratingNow: Int { games.last { $0.time_class == goalSpeed && $0.rated == true }?.side(of: username).me.rating ?? 1200 }

    /// Gets the ladder ready to show or play. A position whose game is gone is swapped for another.
    func readyCloser() {
        var c = closer
        if c.base == 0 { c.base = Closer.base(rating: ratingNow) }
        let pool = closerPool
        if let id = c.current, !pool.contains(where: { $0.id == id }) { c.current = nil; c.moves = [] }
        if c.current == nil, !c.done { c.current = Closer.pick(rung: c.rung, from: pool, recent: c.recent) }
        if c != closer { closer = c; save() }
    }
}

struct CloserView: View {
    @EnvironmentObject private var store: AppStore
    @State private var phase: Phase = .ladder
    @State private var history: [Position] = []
    @State private var last: Move?
    @State private var thinking = false
    @State private var run = 0              // guards against a reply from a game you've left
    @State private var givingUp = false

    enum Phase: Equatable { case ladder, playing, over(won: Bool, why: String, from: Int) }

    private var card: PuzzleCard? { store.closer.current.flatMap { store.cards[$0] } }
    private var report: GameReport? { card.flatMap { store.reports[$0.game] } }

    var body: some View {
        VStack(spacing: 10) {
            switch phase {
            case .ladder: ladder
            case .playing: if let c = card, let r = report { game(c, r) } else { ladder }
            case .over(let won, let why, let from): result(won, why, from)
            }
        }
        .background(Theme.bg)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear { store.readyCloser() }
        .onDisappear { run += 1; thinking = false; if phase == .playing { phase = .ladder } }
    }

    // MARK: the ladder

    @ViewBuilder private var ladder: some View {
        let c = store.closer
        HStack(alignment: .bottom) {
            ScreenHeader(label: c.done ? "ALL TEN CONVERTED" : "A LOSS DROPS YOU ONE RUNG", title: c.done ? "You're a Closer" : "Closer")
            Flaps(text: "\(min(Closer.rungs, c.rung - 1))/\(Closer.rungs)", size: 20)
        }
        .padding(.horizontal, 16)
        if c.current == nil && !c.done {
            Card {
                Text("Nothing got away").font(Theme.title(22))
                Text("Closer uses games you were winning by three pawns or more and didn't win. Once a reviewed game has one, the ladder opens.")
                    .font(.app(size: 15)).foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 16)
            Spacer()
        } else {
            VStack(spacing: 5) {
                ForEach((1...Closer.rungs).reversed(), id: \.self) { n in rung(n, c) }
            }
            .padding(.horizontal, 16).frame(maxHeight: .infinity)
            PrimaryButton(title: c.done ? "Start a tougher ladder" : c.moves.isEmpty ? "Play rung \(c.rung)" : "Resume rung \(c.rung)") {
                if c.done { store.closer.startOver(rating: store.ratingNow); store.save(); store.readyCloser() } else { begin() }
            }
            .padding(.horizontal, 16).padding(.bottom, 10)
        }
    }

    private func rung(_ n: Int, _ c: Closer) -> some View {
        let done = n < c.rung, here = n == c.rung
        return HStack {
            Text("\(n)").font(.app(size: 15, weight: .bold).monospacedDigit()).frame(width: 28, alignment: .leading)
            Text(done ? "Converted" : here ? "You are here" : "").font(.app(size: 15, weight: here ? .bold : .regular))
            Spacer()
            Text(String(c.elo(n))).font(.app(size: 15, weight: here ? .bold : .regular).monospacedDigit())
        }
        .foregroundStyle(done ? Theme.winInk : here ? Color.black.opacity(0.85) : Theme.muted)
        .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 30, maxHeight: 48)
        .background(done ? Theme.winBg : here ? Theme.amber : Theme.card, in: RoundedRectangle(cornerRadius: 9))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Rung \(n), opponent rated \(String(c.elo(n)))\(done ? ", converted" : here ? ", you are here" : "")")
    }

    // MARK: the game

    @ViewBuilder private func game(_ c: PuzzleCard, _ r: GameReport) -> some View {
        let start = r.position(before: c.ply), pos = history.last ?? start, elo = store.closer.elo(store.closer.rung)
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 4) {
                SectionLabel(text: "RUNG \(store.closer.rung) OF \(Closer.rungs) · STOCKFISH AS \(String(elo))")
                Text("Now win it").font(Theme.title(24))
            }
            Spacer()
            Flaps(text: evalText(r.moves[c.ply].before, white: r.playedWhite), size: 20)
        }
        .padding(.horizontal, 16).padding(.top, 8)
        BoardView(position: pos, lastMove: last, flipped: !r.playedWhite, movable: !thinking && pos.whiteToMove == r.playedWhite) { m in play(m, r, pos) }
        VStack(alignment: .leading, spacing: 4) {
            Text(thinking ? "They're thinking…" : pos.inCheck ? "Check. Your move." : "Your move.").font(.app(size: 17, weight: .semibold)).foregroundStyle(.white)
            Text("You \(r.result == "loss" ? "lost" : "drew") this one on \(r.ended.formatted(.dateTime.month(.abbreviated).day())). The number is how far ahead you were. No taking moves back.")
                .font(.app(size: 13.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
        Spacer()
        Button("Give up this one") { givingUp = true }.buttonStyle(SecondaryStyle()).padding(.horizontal, 16).padding(.bottom, 10)
            .confirmationDialog("Giving up counts as a loss.", isPresented: $givingUp, titleVisibility: .visible) {
                Button("Give up", role: .destructive) { end(false, "You gave this one up.") }
                Button("Keep playing", role: .cancel) {}
            }
    }

    /// Starts the game, or picks it up where you left it.
    private func begin() {
        store.readyCloser()
        guard let c = card, let r = report else { return }
        run += 1; thinking = false; history = []
        last = c.ply > 0 ? Move(uci: r.moves[c.ply - 1].uci) : nil
        var pos = r.position(before: c.ply)
        for u in store.closer.moves {
            guard let m = Move(uci: u), pos.isLegal(m) else { history = []; store.closer.moves = []; break }
            pos = pos.played(m); history.append(pos); last = m
        }
        phase = .playing
        let mine = run
        Task {
            await Stockfish.shared.newGame(urgent: true)
            if let p = history.last, mine == run, p.whiteToMove != r.playedWhite { await reply(r, mine) }
        }
    }

    private func play(_ m: Move, _ r: GameReport, _ pos: Position) {
        let queen = Move(from: m.from, to: m.to, promo: .queen)
        let mv = pos.isLegal(m) ? m : queen
        guard pos.isLegal(mv) else { return }
        add(mv, to: pos)
        let mine = run
        Task { await reply(r, mine) }
    }
    private func add(_ m: Move, to pos: Position) {
        history.append(pos.played(m)); last = m
        store.closer.moves.append(m.uci); store.save()
    }

    private func reply(_ r: GameReport, _ mine: Int) async {
        guard let pos = history.last else { return }
        if pos.isCheckmate { end(true, "Checkmate."); return }
        if let why = pos.drawn(history) { end(false, why + " From a winning position, that counts as a loss."); return }
        thinking = true
        let began = Date()
        let res = await Stockfish.shared.search(fen: pos.fen, depth: 10, movetime: 400, elo: store.closer.elo(store.closer.rung), urgent: true)
        let wait = 0.6 - Date().timeIntervalSince(began)
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        guard mine == run else { return }
        guard let m = res.best.flatMap({ Move(uci: $0.move) }).flatMap({ pos.isLegal($0) ? $0 : nil }) ?? pos.legalMoves().first else { return }
        add(m, to: pos)
        guard let now = history.last else { return }
        if now.isCheckmate { end(false, "You were checkmated."); return }
        if let why = now.drawn(history) { end(false, why + " From a winning position, that counts as a loss."); return }
        let score = await Stockfish.shared.search(fen: now.fen, depth: 12, urgent: true).best?.score
        guard mine == run else { return }
        thinking = false
        guard let score else { return }
        if FinishView.resigns(eval: score, moves: history.count / 2) { end(true, "They resigned. You were too far ahead.") }
        else if score <= Closer.lostAt { end(false, "The lead is gone, and now you're the one losing.") }
    }

    // MARK: how it went

    private func end(_ won: Bool, _ why: String) {
        let from = store.closer.rung
        run += 1; thinking = false
        store.closer.finish(won: won)
        store.save(); store.readyCloser(); store.markTrained()
        SessionFlow.shared.finished(.closer)
        phase = .over(won: won, why: why, from: from)
    }

    @ViewBuilder private func result(_ won: Bool, _ why: String, _ from: Int) -> some View {
        let c = store.closer
        ScreenHeader(label: "RUNG \(from) OF \(Closer.rungs)", title: won ? "Closed out" : "It got away again").padding(.horizontal, 16)
        Flaps(text: c.rung == from ? "\(from)" : c.done ? "10/10" : "\(from)→\(c.rung)", size: 52).padding(.vertical, 28)
        VStack(alignment: .leading, spacing: 8) {
            Text(why).font(.app(size: 17, weight: .semibold)).foregroundStyle(won ? Theme.green : Theme.amber)
            Text(won ? (c.done ? "That was the last one. All ten converted." : "Next opponent: \(String(c.elo(c.rung))).")
                 : from == 1 ? "You're on the first rung, so you stay there." : "You drop one rung. Win the next to get it back.")
                .font(.app(size: 15)).foregroundStyle(Theme.muted)
        }
        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
        Spacer()
        PrimaryButton(title: "Back to the ladder") { phase = .ladder }.padding(.horizontal, 16).padding(.bottom, 10)
    }
}

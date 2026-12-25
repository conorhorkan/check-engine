import SwiftUI

/// "Finish it": games you were winning and didn't win, from the last moment you still had them.
struct FinishView: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject private var flow = SessionFlow.shared
    @State private var ids: [String] = []
    @State private var index = 0
    @State private var loaded = false

    @State private var history: [Position] = []
    @State private var last: Move?
    @State private var thinking = false
    @State private var eval = 0              // your view, centipawns
    @State private var state: Phase = .playing
    @State private var slipped = false       // lost the advantage at least once this time
    @State private var attempt = 0

    enum Phase: Equatable { case playing, won, slipped(String) }
    /// Stockfish resigns once you're nine pawns up and have shown you can hold on to it.
    static func resigns(eval: Int, moves: Int) -> Bool { eval >= 900 && moves >= 8 }

    private var card: PuzzleCard? { index < ids.count ? store.cards[ids[index]] : nil }

    var body: some View {
        VStack(spacing: 10) {
            ScreenHeader(label: "FINISH IT", title: "Win it this time").padding(.horizontal, 16)
            if let c = card, let r = store.reports[c.game] {
                let start = r.position(before: c.ply), pos = history.last ?? start
                BoardView(position: pos, lastMove: last, flipped: !r.playedWhite,
                          movable: state == .playing && !thinking && pos.whiteToMove == r.playedWhite) { m in play(m, r, pos) }
                ProgressView(value: WinChance.of(eval), total: 100).tint(eval >= 150 ? Theme.green : Theme.amber)
                    .padding(.horizontal, 16).accessibilityLabel("Your winning chances").accessibilityValue("\(Int(WinChance.of(eval).rounded()))%")
                Group {
                    switch state {
                    case .playing:
                        Text(thinking ? "Stockfish (\(String(r.oppRating))) is thinking…" : pos.inCheck ? "Check. Your move." : "You're winning. Keep it.")
                            .font(.app(size: 17, weight: .semibold)).foregroundStyle(.white)
                        Text("You were \(evalText(r.moves[c.ply].before, white: r.playedWhite)) against \(r.oppName) (\(String(r.oppRating))) on \(r.ended.formatted(.dateTime.month(.abbreviated).day())) and \(r.result == "loss" ? "lost" : "drew").")
                            .font(.app(size: 13.5)).foregroundStyle(Theme.muted)
                    case .won:
                        Text(pos.isCheckmate ? "Checkmate. You finished it." : "Stockfish resigns. You finished it.").font(.app(size: 17, weight: .semibold)).foregroundStyle(Theme.green)
                        Text(slipped ? "It took a second go, so it'll come back tomorrow." : "First try. It comes back in a few days to make sure.").font(.app(size: 13.5)).foregroundStyle(Theme.muted)
                    case .slipped(let why):
                        Text(why).font(.app(size: 17, weight: .semibold)).foregroundStyle(Theme.amber)
                        Text("Take the last move back and look for a safer one, or start again.").font(.app(size: 13.5)).foregroundStyle(Theme.muted)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
                Spacer()
                HStack(spacing: 8) {
                    switch state {
                    case .won:
                        if index + 1 < ids.count, !flow.active { Button("Next game") { index += 1; begin() }.buttonStyle(SecondaryStyle(primary: true)) }
                        else { Button("Play it again") { begin() }.buttonStyle(SecondaryStyle()) }
                    case .slipped:
                        Button("Start again") { begin(again: true) }.buttonStyle(SecondaryStyle())
                        Button("Take it back") { takeBack(r) }.buttonStyle(SecondaryStyle(primary: true))
                    case .playing:
                        Button("Start again") { begin(again: true) }.buttonStyle(SecondaryStyle()).disabled(history.isEmpty || thinking)
                        if ids.count > 1 { Button("Another game") { index = (index + 1) % ids.count; begin() }.buttonStyle(SecondaryStyle()).disabled(thinking) }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 10)
            } else {
                Card {
                    Text("Nothing got away").font(Theme.title(22))
                    Text("When you're three pawns up or more in a game and don't win it, that position turns up here to play again.")
                        .font(.app(size: 15)).foregroundStyle(Theme.muted)
                }
                .padding(.horizontal, 16)
                Spacer()
            }
        }
        .background(Theme.bg)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            let due = store.dueFinishes.map(\.id)
            ids = due.isEmpty ? store.cards.values.filter { $0.kind == .finish && store.reports[$0.game] != nil }.sorted { ($0.due, $0.id) < ($1.due, $1.id) }.map(\.id) : due
            begin()
        }
        .onDisappear { attempt += 1 }
    }

    private func begin(again: Bool = false) {
        attempt += 1; history = []; last = nil; thinking = false; state = .playing
        if !again { slipped = false }
        if let c = card, let r = store.reports[c.game] {
            eval = (r.playedWhite ? 1 : -1) * r.moves[c.ply].before
            last = c.ply > 0 ? Move(uci: r.moves[c.ply - 1].uci) : nil
        }
        Task { await Stockfish.shared.newGame(urgent: true) }
    }

    private func play(_ m: Move, _ r: GameReport, _ pos: Position) {
        let queen = Move(from: m.from, to: m.to, promo: .queen)
        let mv = pos.isLegal(m) ? m : queen
        guard pos.isLegal(mv) else { return }
        history.append(pos.played(mv)); last = mv
        let run = attempt
        Task { await reply(r, run) }
    }

    private func reply(_ r: GameReport, _ run: Int) async {
        guard let pos = history.last else { return }
        if pos.isCheckmate { win(); return }
        if let why = pos.drawn(history) { slip(why); return }
        thinking = true
        let began = Date()
        let res = await Stockfish.shared.search(fen: pos.fen, depth: 10, movetime: 400, elo: r.oppRating, urgent: true)
        let wait = 0.6 - Date().timeIntervalSince(began)
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        guard run == attempt else { return }
        if let m = res.best.flatMap({ Move(uci: $0.move) }), pos.isLegal(m) { history.append(pos.played(m)); last = m }
        guard let now = history.last else { return }
        if now.isCheckmate { thinking = false; eval = -10000; slip("Checkmate. This one got away again."); return }
        if let why = now.drawn(history) { thinking = false; slip(why); return }
        let check = await Stockfish.shared.search(fen: now.fen, depth: 12, urgent: true)   // full strength: do you still have it?
        guard run == attempt else { return }
        thinking = false
        eval = check.best?.score ?? eval
        if Self.resigns(eval: eval, moves: history.count / 2) { win() }
        else if eval <= 0 { slip("The advantage is gone.") }
    }

    private func win() {
        state = .won; eval = 10000
        if !slipped, let c = card { store.grade(c.id, solved: true) }
        store.markTrained(); flow.finished(.finish)
    }
    private func slip(_ why: String) {
        state = .slipped(why)
        if !slipped, let c = card { slipped = true; store.grade(c.id, solved: false) }
        store.markTrained(); flow.finished(.finish)   // trying counts
    }
    private func takeBack(_ r: GameReport) {
        while let p = history.last, p.whiteToMove == r.playedWhite { _ = p; history.removeLast() }   // their reply
        if !history.isEmpty { history.removeLast() }                                                  // your move
        last = nil; state = .playing; attempt += 1
        let run = attempt
        let pos = history.last ?? card.map { r.position(before: $0.ply) }
        Task {
            guard let pos else { return }
            let s = await Stockfish.shared.search(fen: pos.fen, depth: 12, urgent: true).best?.score
            if run == attempt, let s { eval = s }
        }
    }
}

extension Position {
    /// Why this position is a draw, if it is. `history`: every position since the game was picked up.
    func drawn(_ history: [Position]) -> String? {
        if isStalemate { return "Stalemate: only a draw." }
        if halfmove >= 100 { return "A draw by the 50-move rule." }
        if isBare { return "A draw: nobody has enough left to mate." }
        if history.filter({ $0.epd == epd }).count >= 3 { return "A draw: the same position three times." }
        return nil
    }
}

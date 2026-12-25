import SwiftUI

/// Finish a game from any position against Stockfish limited to a rating.
struct PlayOutView: View {
    let fen: String
    let elo: Int
    let playWhite: Bool
    let title: String

    @State private var history: [Position] = []
    @State private var last: Move?
    @State private var thinking = false
    @State private var sans: [String] = []
    @State private var run = 0          // guards against a reply from before "Start again"

    private var pos: Position { history.last ?? Position(fen: fen) ?? .start }

    var body: some View {
        VStack(spacing: 12) {
            ScreenHeader(label: "PLAY IT OUT · STOCKFISH AS \(String(elo))", title: title).padding(.horizontal, 16)
            BoardView(position: pos, lastMove: last, flipped: !playWhite, movable: !thinking && pos.whiteToMove == playWhite && !over) { m in
                play(m)
            }
            .padding(.horizontal, 10)
            Text(status).font(.app(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
            ScrollView(.horizontal, showsIndicators: false) {
                Text(moveText)
                    .font(.app(size: 13).monospaced()).foregroundStyle(Theme.muted).padding(.horizontal, 16)
            }
            Spacer()
            HStack(spacing: 8) {
                Button("Take back") { takeBack() }.buttonStyle(SecondaryStyle()).disabled(thinking || history.count < 2)
                Button("Start again") { run += 1; thinking = false; history = []; sans = []; last = nil; Task { await engineIfNeeded() } }.buttonStyle(SecondaryStyle())
            }
            .padding(.horizontal, 16).padding(.bottom, 10)
        }
        .background(Theme.bg)
        .toolbar(.hidden, for: .navigationBar)
        .onDisappear { run += 1 }
        .task { await Stockfish.shared.newGame(urgent: true); await engineIfNeeded() }
    }

    private var moveText: String {
        let start = Position(fen: fen) ?? .start
        var n = start.fullmove, white = start.whiteToMove, out: [String] = []
        for s in sans {
            out.append(white ? "\(n). \(s)" : (out.isEmpty ? "\(n)… \(s)" : s))
            if !white { n += 1 }
            white.toggle()
        }
        return out.joined(separator: "  ")
    }

    private var over: Bool { pos.legalMoves().isEmpty || pos.halfmove >= 100 || repeated || pos.isBare }
    private var repeated: Bool { ([Position(fen: fen) ?? .start] + history).filter { $0.epd == pos.epd }.count >= 3 }
    private var status: String {
        if pos.isCheckmate { return pos.whiteToMove == playWhite ? "Checkmate. Stockfish wins this one." : "Checkmate. You converted it." }
        if pos.isStalemate { return "Stalemate: a draw." }
        if pos.halfmove >= 100 { return "Draw by the 50-move rule." }
        if repeated { return "Draw: the same position three times." }
        if pos.isBare { return "Draw: nobody has enough left to mate." }
        if thinking { return "Stockfish (\(String(elo))) is thinking…" }
        return pos.inCheck ? "Check. Your move." : "Your move as \(playWhite ? "White" : "Black")."
    }

    private func play(_ m: Move) {
        sans.append(pos.san(m))
        history.append(pos.played(m)); last = m
        Task { await engineIfNeeded() }
    }

    private func engineIfNeeded() async {
        guard !over, pos.whiteToMove != playWhite else { return }
        thinking = true
        let started = Date(), mine = run
        let r = await Stockfish.shared.search(fen: pos.fen, depth: 10, movetime: 400, elo: elo, urgent: true)
        let wait = 0.6 - Date().timeIntervalSince(started)
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        guard mine == run else { return }
        if let u = r.best?.move, let m = Move(uci: u), pos.isLegal(m) || pos.isLegal(Move(from: m.from, to: m.to, promo: .queen)) {
            let mm = pos.isLegal(m) ? m : Move(from: m.from, to: m.to, promo: .queen)
            sans.append(pos.san(mm)); history.append(pos.played(mm)); last = mm
        }
        thinking = false
    }

    private func takeBack() {
        // Remove the engine's reply and your move.
        let n = pos.whiteToMove == playWhite ? 2 : 1
        history.removeLast(min(n, history.count)); sans.removeLast(min(n, sans.count)); last = nil
    }
}

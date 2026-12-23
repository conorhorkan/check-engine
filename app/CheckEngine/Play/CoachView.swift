import SwiftUI

/// Play a full game against Stockfish at a chosen strength. Each of your moves is rated as you play it,
/// with the better move when there was one, and a chance to take mistakes back.
struct CoachView: View {
    @EnvironmentObject private var store: AppStore
    @AppStorage("coachElo") private var elo = 0
    @AppStorage("coachColour") private var colour = "white"
    @AppStorage("coachPause") private var pauseOnMistakes = true

    @State private var playing = false
    @State private var white = true
    @State private var positions: [Position] = [.start]
    @State private var moves: [Move] = []
    @State private var evals: [Int?] = [nil]              // White's view, one per position
    @State private var lines: [[Stockfish.Line]] = [[]]   // engine lines, one per position
    @State private var prep: Task<Stockfish.Result, Never>?
    @State private var phase: Phase = .yours
    @State private var feedback: MoveReview?
    @State private var alternatives: [(san: String, cp: Int)] = []
    @State private var punish: String?                    // their best answer to your move
    @State private var hint = 0                           // 1: which piece, 2: the move
    @State private var hintMove: Move?
    @State private var report: GameReport?
    @State private var resigned = false
    @State private var game = 0                           // guards against replies from an abandoned game

    enum Phase { case yours, rating, held, thinking, over }

    private var pos: Position { positions[positions.count - 1] }

    var body: some View {
        Group { if playing { board } else { setup } }
            .background(Theme.bg)
            .toolbar(.hidden, for: .navigationBar)
            .onAppear { if elo == 0 { elo = suggestedElo } }
            .onDisappear { prep?.cancel() }
    }

    private var suggestedElo: Int {
        let mine = store.games(speeds: store.goalSpeed).last.map { $0.side(of: store.username).me.rating } ?? 1200
        return max(600, min(2800, Int((Double(mine) / 50).rounded()) * 50))
    }

    // MARK: setup

    private var setup: some View {
        ScrollView { VStack(alignment: .leading, spacing: 14) {
            ScreenHeader(label: "COACHED GAME", title: "Play Stockfish")
            if let g = store.coachGame {
                Card {
                    SectionLabel(text: "UNFINISHED GAME")
                    HStack {
                        Text("Move \(g.moves.count / 2 + 1) as \(g.white ? "White" : "Black") vs \(String(g.elo))").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                        Spacer()
                        Button("Resume") { resume(g) }.font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                            .padding(.horizontal, 16).padding(.vertical, 9).background(Theme.green, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
            Card {
                SectionLabel(text: "STRENGTH")
                HStack(alignment: .firstTextBaseline) {
                    Text(String(elo)).font(Theme.title(34)).foregroundStyle(Theme.amber)
                    Spacer()
                    Button("Match my rating") { elo = suggestedElo }.font(.system(size: 13, weight: .semibold))
                }
                Slider(value: Binding(get: { Double(max(600, elo)) }, set: { elo = Int($0) }), in: 600...2800, step: 50).tint(Theme.green)
                    .accessibilityLabel("Strength")
                Text(elo < 1320 ? "Below 1320 the strength is approximate." : "Stockfish plays at about this rating.").font(.system(size: 12.5)).foregroundStyle(Theme.dim)
            }
            Card {
                SectionLabel(text: "YOU PLAY")
                Picker("You play", selection: $colour) {
                    Text("White").tag("white"); Text("Black").tag("black"); Text("Random").tag("random")
                }
                .pickerStyle(.segmented)
                Toggle(isOn: $pauseOnMistakes) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Stop me on mistakes").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                        Text("Pauses so you can try again before Stockfish replies.").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                    }
                }
                .tint(Theme.green)
            }
            PrimaryButton(title: store.coachGame == nil ? "Start game" : "Start a new game") { start() }
            history
        }
        .padding(.horizontal, 16).padding(.bottom, 24) }
    }

    @ViewBuilder private var history: some View {
        let past = store.coachHistory.prefix(10)
        if !past.isEmpty {
            SectionLabel(text: "PAST GAMES").padding(.top, 6)
            VStack(spacing: 0) {
                ForEach(Array(past.enumerated()), id: \.element.id) { i, r in
                    if i > 0 { Divider().overlay(Theme.line) }
                    NavigationLink(value: Route.review(r.id, r.keyPly ?? 0)) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(r.result == "win" ? "Beat" : r.result == "draw" ? "Drew with" : "Lost to") Stockfish \(String(r.oppRating))").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                                Text("\(r.ended.formatted(.dateTime.month(.abbreviated).day())) · \((r.moves.count + 1) / 2) moves · \(r.opening.map(OpeningNames.family) ?? "No opening")").font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(1)
                            }
                            Spacer()
                            Text("\(Int(r.accuracy.rounded()))%").font(.system(size: 15, weight: .bold).monospacedDigit()).foregroundStyle(.white)
                            Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.dim)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 11).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            Text("The percentage is your accuracy. Mistakes from these games come up in Puzzles.").font(.system(size: 12)).foregroundStyle(Theme.dim)
        }
    }

    // MARK: game

    private var board: some View {
        VStack(spacing: 10) {
            ScreenHeader(label: "STOCKFISH AS \(String(elo))", title: phase == .over ? resultTitle : "Coached game").padding(.horizontal, 16)
            BoardView(position: pos, lastMove: moves.last, flipped: !white, movable: phase == .yours, arrows: arrows,
                      marks: hint == 1 ? hintMove.map { [$0.from: Theme.amber.opacity(0.55)] } ?? [:] : [:]) { play($0) }
                .padding(.leading, 18)
                .overlay(alignment: .leading) { EvalBar(cp: (white ? 1 : -1) * (evals.last { $0 != nil } ?? 0)!) }   // as tall as the board
                .padding(.horizontal, 10).layoutPriority(1)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let r = report { summary(r) } else { coach }
                    if !moves.isEmpty { Text(moveText).font(.system(size: 13).monospaced()).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
            }
            buttons.padding(.horizontal, 16).padding(.bottom, 10)
        }
    }

    private var arrows: [BoardArrow] {
        if hint == 2, let h = hintMove { return [BoardArrow(from: h.from, to: h.to, color: Theme.amber.opacity(0.9))] }
        return []
    }

    @ViewBuilder private var coach: some View {
        Card {
            if let f = feedback {
                HStack(spacing: 8) {
                    CategoryBadge(category: f.category)
                    Text("\(f.san) · \(f.category.label)").font(.system(size: 17, weight: .bold)).foregroundStyle(f.category == .book ? .white : f.category.color)
                    Spacer()
                    Text(evalText(white ? f.after : -f.after)).font(.system(size: 14, weight: .bold).monospacedDigit()).foregroundStyle(Theme.muted)
                }
                Text(explain(f)).font(.system(size: 14)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Text(status).font(.system(size: feedback == nil ? 17 : 14, weight: .semibold)).foregroundStyle(.white)
        }
    }

    private var status: String {
        switch phase {
        case .yours: hint == 1 ? "Hint: move the highlighted piece." : pos.inCheck ? "Check. Your move." : "Your move."
        case .rating: "Checking your move…"
        case .held: "Try again, or play on?"
        case .thinking: "Stockfish is thinking…"
        case .over: resultTitle
        }
    }

    private func explain(_ f: MoveReview) -> String {
        let others = alternatives.filter { $0.san != f.san }
        let list = others.prefix(2).map { "\($0.san) (\(evalText($0.cp)))" }.joined(separator: " or ")
        switch f.category {
        case .book: return "A known opening move."
        case .brilliant: return "A sound sacrifice."
        case .great: return "The only move that keeps your position."
        case .best: return "Stockfish's first choice."
        case .excellent: return others.isEmpty ? "As good as it gets." : "Nearly the best. Stockfish slightly prefers \(others[0].san)."
        case .good: return "Fine. Better: \(list)."
        case .inaccuracy, .mistake, .blunder:
            return "Better: \(list).\(punish.map { " After \(f.san) they can play \($0)." } ?? "")"
        }
    }

    @ViewBuilder private var buttons: some View {
        HStack(spacing: 8) {
            switch phase {
            case .held:
                Button("Try again") { undo(1) }.buttonStyle(SecondaryStyle(primary: true))
                Button("Play on") { Task { await reply() } }.buttonStyle(SecondaryStyle())
            case .over:
                if let r = report { NavigationLink(value: Route.review(r.id, r.keyPly ?? 0)) { Text("Review game") }.buttonStyle(SecondaryStyle()) }
                Button("New game") { playing = false }.buttonStyle(SecondaryStyle(primary: true))
            default:
                Button(hint == 1 ? "Show move" : "Hint") { showHint() }.buttonStyle(SecondaryStyle()).disabled(phase != .yours || hint == 2)
                Button("Take back") { undo(2) }.buttonStyle(SecondaryStyle()).disabled(phase != .yours || moves.count < 2)
                Button("Resign") { resigned = true; Task { await finish() } }.buttonStyle(SecondaryStyle()).disabled(phase != .yours || moves.count < 2)
            }
        }
    }

    private func summary(_ r: GameReport) -> some View {
        Card {
            HStack {
                FlapStat(label: "YOU", value: String(Int(r.accuracy.rounded())), width: 3)
                FlapStat(label: "STOCKFISH", value: String(Int(r.oppAccuracy.rounded())), width: 3)
            }
            Text("Accuracy, out of 100.").font(.system(size: 12.5)).foregroundStyle(Theme.dim)
            let shown = Category.allCases.filter { r.count($0) > 0 }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 8) {
                ForEach(shown, id: \.self) { c in
                    HStack(spacing: 8) {
                        CategoryBadge(category: c)
                        Text("\(c.label) · \(r.count(c))").font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    }
                }
            }
        }
    }

    private var moveText: String {
        moves.indices.map { i in
            let san = positions[i].san(moves[i])
            return i % 2 == 0 ? "\(i / 2 + 1). \(san)" : san
        }.joined(separator: " ")
    }

    // MARK: rules

    private var over: Bool {
        if pos.legalMoves().isEmpty || pos.halfmove >= 100 { return true }
        if positions.filter({ $0.epd == pos.epd }).count >= 3 { return true }
        return bare
    }
    /// Neither side can mate: bare kings, or one minor piece.
    private var bare: Bool {
        let rest = pos.boardFEN.lowercased().filter { "pnbrq".contains($0) }
        return rest.isEmpty || rest == "n" || rest == "b"
    }
    private var result: String {
        if resigned { return "loss" }
        if pos.isCheckmate { return pos.whiteToMove == white ? "loss" : "win" }
        return "draw"
    }
    private var resultTitle: String {
        switch result { case "win": "You won"; case "loss": resigned ? "You resigned" : "Stockfish won"; default: "Draw" }
    }

    private func start() {
        game += 1
        store.coachGame = nil; store.saveCoach()
        white = colour == "random" ? Bool.random() : colour == "white"
        positions = [.start]; moves = []; evals = [nil]; lines = [[]]
        feedback = nil; report = nil; resigned = false; punish = nil; alternatives = []; clearHint()
        playing = true
        if white { prepare() } else { Task { await reply() } }
    }

    private func resume(_ g: CoachGame) {
        game += 1
        elo = g.elo; white = g.white
        positions = [.start]; moves = []
        for m in g.moves.compactMap({ Move(uci: $0) }) where pos.isLegal(m) { positions.append(pos.played(m)); moves.append(m) }
        evals = positions.indices.map { $0 < g.evals.count ? g.evals[$0] : nil }
        lines = positions.map { _ in [] }
        feedback = nil; report = nil; resigned = false; punish = nil; alternatives = []
        playing = true
        if pos.whiteToMove == white { prepare() } else { Task { await reply() } }
    }

    /// Remembers the game each time it's your move, so you can leave and come back.
    private func keep() {
        guard !moves.isEmpty else { return }
        store.coachGame = CoachGame(elo: elo, white: white, moves: moves.map(\.uci), evals: evals); store.saveCoach()
    }

    private func clearHint() { hint = 0; hintMove = nil }

    /// Look at the position while you think, so your move is rated straight away.
    private func prepare() {
        phase = .yours; clearHint(); keep()
        let fen = pos.fen
        prep = Task { await Stockfish.shared.search(fen: fen, depth: 14, multiPV: 3, urgent: true) }
        let g = game, n = positions.count
        Task {
            guard let r = await prep?.value, g == game, positions.count == n, pos.fen == fen else { return }
            record(r, at: n - 1)
        }
    }

    private func record(_ r: Stockfish.Result, at i: Int) {
        guard let b = r.best else { return }
        evals[i] = positions[i].whiteToMove ? b.score : -b.score
        lines[i] = r.lines
    }

    private func push(_ m: Move) {
        positions.append(pos.played(m)); moves.append(m); evals.append(nil); lines.append([])
        if pos.isCheckmate { evals[evals.count - 1] = pos.whiteToMove ? -10000 : 10000 }
        else if over { evals[evals.count - 1] = 0 }
    }

    private func play(_ raw: Move) {
        guard phase == .yours else { return }
        let queen = Move(from: raw.from, to: raw.to, promo: .queen)
        let m = pos.isLegal(raw) ? raw : queen
        guard pos.isLegal(m) else { return }
        phase = .rating; clearHint(); feedback = nil
        let i = positions.count - 1, g = game, before = pos
        push(m)
        Task {
            if let r = await prep?.value, g == game { record(r, at: i) }
            guard g == game else { return }
            punish = nil
            if evals[i + 1] == nil {
                let r = await Stockfish.shared.search(fen: pos.fen, depth: 14, urgent: true)
                guard g == game else { return }
                record(r, at: i + 1)
                punish = r.best.flatMap { Move(uci: $0.move) }.map { pos.san($0) }
            }
            alternatives = lines[i].compactMap { l in Move(uci: l.move).map { (before.san($0), l.score) } }
            let f = rated(i)
            feedback = f
            if over { await finish() }
            else if pauseOnMistakes, [.mistake, .blunder].contains(f.category) { phase = .held }
            else { await reply() }
        }
    }

    private func reply() async {
        let g = game
        phase = .thinking
        let began = Date()
        let r = await Stockfish.shared.search(fen: pos.fen, depth: elo >= 2000 ? 18 : 10, movetime: elo >= 2000 ? 900 : 400, elo: elo, urgent: true)
        let wait = 0.7 - Date().timeIntervalSince(began)
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        guard g == game, phase == .thinking else { return }
        guard let m = (r.best.flatMap { Move(uci: $0.move) }).flatMap({ pos.isLegal($0) ? $0 : nil }) ?? pos.legalMoves().first else { return }
        push(m)
        if over { await finish() } else { prepare() }
    }

    /// Back to your move: 1 undoes a move Stockfish hasn't answered, 2 undoes its answer too.
    private func undo(_ n: Int) {
        guard moves.count >= n else { return }
        prep?.cancel()
        // A mistake you take back still becomes a puzzle.
        if let f = feedback, [.mistake, .blunder].contains(f.category), moves[moves.count - n].uci == f.uci {
            store.addCoached(makeReport(id: "coach-slip-\(UUID().uuidString)", timeClass: "coach-slip", keyPly: moves.count - n), only: moves.count - n)
        }
        positions.removeLast(n); moves.removeLast(n); evals.removeLast(n); lines.removeLast(n)
        feedback = nil; punish = nil
        if pos.whiteToMove == white { prepare() } else { Task { await reply() } }
    }

    private func showHint() {
        let g = game, n = positions.count
        Task {
            guard let u = await prep?.value.best?.move, g == game, positions.count == n, phase == .yours else { return }
            hintMove = Move(uci: u); hint += 1
        }
    }

    private func rated(_ i: Int) -> MoveReview {
        let before = evals[i] ?? 0, sign = positions[i].whiteToMove ? 1 : -1
        let drop = WinChance.of(sign * before) - WinChance.of(sign * (evals[i + 1] ?? before))
        // A named opening isn't always a good one (1. f3), so "book" also has to hold up.
        let inBook = i < 30 && drop < 5 && positions[1...(i + 1)].allSatisfy { OpeningNames.name($0) != nil }
        return Analyzer.review(moves[i], in: positions[i], mine: positions[i].whiteToMove == white, inBook: inBook,
                               lines: lines[i], before: before, after: evals[i + 1] ?? before)
    }

    private func finish() async {
        let g = game
        phase = .over; clearHint()
        if resigned, let r = await prep?.value, g == game { record(r, at: positions.count - 1) }
        guard g == game else { return }
        // The opening reply when you're Black, and any other gap, has no eval of its own yet.
        for i in positions.indices where evals[i] == nil || (lines[i].isEmpty && !positions[i].legalMoves().isEmpty && i < moves.count) {
            let r = await Stockfish.shared.search(fen: positions[i].fen, depth: 12, multiPV: 2, urgent: true)
            guard g == game else { return }
            record(r, at: i)
        }
        let r = makeReport(id: "coach-\(UUID().uuidString)", timeClass: "coach")
        store.addCoached(r)
        report = r
    }

    private func makeReport(id: String, timeClass: String, keyPly: Int? = nil) -> GameReport {
        let reviews = moves.indices.map(rated), ev = evals.map { $0 ?? 0 }, sign = white ? 1 : -1
        let drops = reviews.indices.filter { reviews[$0].mine }.map { ($0, WinChance.of(sign * reviews[$0].before) - WinChance.of(sign * reviews[$0].after)) }
        return GameReport(
            id: id, playedWhite: white, myRating: suggestedElo, oppRating: elo, oppName: "Stockfish", result: result,
            timeClass: timeClass, ended: Date(), startFEN: positions[0].fen, moves: reviews,
            accuracy: Analyzer.accuracy(reviews, ev, mine: true, whiteFirst: true), oppAccuracy: Analyzer.accuracy(reviews, ev, mine: false, whiteFirst: true),
            opening: positions.prefix(30).compactMap { OpeningNames.name($0) }.last, keyPly: keyPly ?? drops.filter { $0.1 >= 8 }.max { $0.1 < $1.1 }?.0,
            brilliantPly: reviews.indices.first { reviews[$0].mine && reviews[$0].category == .brilliant },
            lostFromBetter: result != "win" && ev.contains { sign * $0 >= 150 }, clockUsed: nil)
    }
}

import SwiftUI

/// A puzzle built from one of your own mistakes.
struct Puzzle {
    let card: PuzzleCard
    let report: GameReport
    var move: MoveReview { report.moves[card.ply] }
    var position: Position { report.position(before: card.ply) }
    var answers: [String] { [move.best] + (move.altClose && move.alt != nil ? [move.alt!] : []) }
    var context: String {
        "\(report.result == "win" ? "Won" : report.result == "draw" ? "Drew" : "Lost") vs \(report.oppRating) · \(report.ended.formatted(.dateTime.month(.abbreviated).day())) · \(report.moveNumber(card.ply)) you played \(move.san)"
    }
}

/// P3: full-bleed board with streak / solved / due flaps. Your session works through due puzzles.
struct PuzzlesView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: Router

    @State private var queue: [String] = []
    @State private var solvedToday = 0
    @State private var current: Puzzle?
    @State private var board: Position = .start
    @State private var last: Move?
    @State private var misses = 0
    @State private var state: Phase = .solving
    @State private var arrows: [BoardArrow] = []
    @State private var started = false
    @State private var sessionDone = false

    enum Phase { case solving, wrong, solved, revealed }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 5) {
                    SectionLabel(text: "FROM YOUR GAMES")
                    Text("Puzzles").font(Theme.title())
                }
                Spacer()
                NavigationLink(value: Route.threats) {
                    Label("Spot threats", systemImage: "eye").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 9).background(Theme.card, in: Capsule())
                }
            }
            .padding(.horizontal, 16).padding(.top, 8)
            HStack {
                FlapStat(label: "STREAK", value: String(store.streak), width: 2)
                FlapStat(label: "SOLVED", value: String(solvedToday), width: 2)
                FlapStat(label: "DUE", value: String(store.duePuzzles.count), width: 3)
            }
            .padding(.vertical, 12)
            if let p = current {
                BoardView(position: board, lastMove: last, flipped: !p.report.playedWhite, movable: state == .solving || state == .wrong,
                          arrows: arrows, marks: hintSquare.map { [$0: Theme.amber.opacity(0.55)] } ?? [:]) { m in answer(m) }
                Text(p.context).font(.system(size: 12.5)).foregroundStyle(Theme.dim).lineLimit(1).minimumScaleFactor(0.8)
                    .padding(.horizontal, 16).padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
                feedback(p).padding(.horizontal, 16).padding(.top, 6)
                Spacer(minLength: 8)
                actions(p).padding(.horizontal, 16).padding(.bottom, 10)
            } else {
                empty.padding(16)
                Spacer()
            }
        }
        .background(Theme.bg)
        .onAppear { if !started { started = true; startSession() } }
        .onChange(of: router.startSession) { _, go in if go { router.startSession = false; startSession() } }
        .onChange(of: store.cards.count) { _, _ in if current == nil && !sessionDone { startSession() } }
    }

    private func startSession() {
        sessionDone = false
        var ids = store.duePuzzles.prefix(10).map(\.id)
        if ids.count < 6 {
            // Top up with the puzzles you've found hardest, even if not due yet.
            let extra = store.cards.values.filter { $0.kind == .move && !ids.contains($0.id) && store.reports[$0.game] != nil }
                .sorted { ($0.box, $0.due) < ($1.box, $1.due) }.prefix(6 - ids.count).map(\.id)
            ids += extra
        }
        queue = ids
        next()
    }

    private func next() {
        arrows = []; misses = 0; state = .solving; last = nil; hintSquare = nil
        guard let id = queue.first, let c = store.cards[id], let r = store.reports[c.game] else {
            if current != nil { sessionDone = true; store.markTrained() }
            current = nil; return
        }
        queue.removeFirst()
        let p = Puzzle(card: c, report: r)
        current = p; board = p.position
        if c.ply > 0, let m = Move(uci: r.moves[c.ply - 1].uci) { last = m }
    }

    private func answer(_ m: Move) {
        guard let p = current else { return }
        if p.answers.contains(m.uci) || p.answers.contains(Move(from: m.from, to: m.to, promo: .queen).uci) && p.position[m.from]?.kind == .pawn {
            board = board.played(m); last = m; arrows = []
            if state == .solving && misses == 0 { solvedToday += 1 }
            store.grade(p.card.id, solved: misses == 0)
            state = .solved
            // Show their best reply, so you see why it works.
            if p.move.bestLine.count > 1, let reply = Move(uci: p.move.bestLine[1]) {
                Task {
                    try? await Task.sleep(for: .milliseconds(650))
                    if state == .solved, current?.card.id == p.card.id, board.isLegal(reply) { board = board.played(reply); last = reply }
                }
            }
        } else {
            misses += 1; state = .wrong
            if misses >= 2 { hintSquare = Move(uci: p.move.best)?.from }
        }
    }
    @State private var hintSquare: Square?

    @ViewBuilder private func feedback(_ p: Puzzle) -> some View {
        switch state {
        case .solving:
            Text("Find the best move for \(p.report.playedWhite ? "White" : "Black").").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .wrong:
            VStack(alignment: .leading, spacing: 3) {
                Text("Not that one. Try again.").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.red)
                if misses >= 2, let h = hintSquare, let pc = p.position[h] {
                    Text("Hint: move your \(String(describing: pc.kind)) on \(h.name).").font(.system(size: 14)).foregroundStyle(Theme.amber)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .solved:
            VStack(alignment: .leading, spacing: 3) {
                Text(misses == 0 ? "Correct: \(p.move.bestSan)" : "That's it: \(p.move.bestSan). It'll come back tomorrow.")
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.green)
                Text("In the game, \(p.move.san) cost about \(abs(p.move.before - p.move.after) / 100) pawn\(abs(p.move.before - p.move.after) >= 200 ? "s" : "") of advantage.")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .revealed:
            Text("The move was \(p.move.bestSan). It'll come back tomorrow.").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.amber)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func actions(_ p: Puzzle) -> some View {
        switch state {
        case .solved, .revealed:
            HStack(spacing: 8) {
                NavigationLink(value: Route.review(p.report.id, p.card.ply)) { Text("See the game") }.buttonStyle(SecondaryStyle())
                Button(queue.isEmpty ? "Finish" : "Next puzzle") { next() }.buttonStyle(SecondaryStyle(primary: true))
            }
        default:
            HStack(spacing: 8) {
                Button("Show me") {
                    if let b = Move(uci: p.move.best) { arrows = [BoardArrow(from: b.from, to: b.to)] }
                    store.grade(p.card.id, solved: false); state = .revealed
                }
                .buttonStyle(SecondaryStyle())
                Button("Skip") { queue.append(p.card.id); next() }.buttonStyle(SecondaryStyle())
            }
        }
    }

    @ViewBuilder private var empty: some View {
        if sessionDone {
            Card {
                Text("Session done").font(Theme.title(24))
                Text("You solved \(solvedToday) today. Your streak is \(store.streak) day\(store.streak == 1 ? "" : "s"). Puzzles you missed come back tomorrow.")
                    .font(.system(size: 15)).foregroundStyle(Theme.muted)
                NavigationLink(value: Route.threats) { Text("Spot threats next") }.buttonStyle(SecondaryStyle(primary: true))
                Button("Another round") { startSession() }.buttonStyle(SecondaryStyle())
            }
        } else if store.cards.isEmpty {
            Card {
                Text("No puzzles yet").font(Theme.title(24))
                Text(store.analysing != nil
                     ? "Stockfish is reviewing your games. Every mistake it finds becomes a puzzle here."
                     : "When Stockfish finds a mistake in your games, it turns up here as a puzzle. Play a game, then come back.")
                    .font(.system(size: 15)).foregroundStyle(Theme.muted)
                if let a = store.analysing { AnalysisProgress(done: a.done, total: a.total, current: a.current) }
            }
        } else {
            Card {
                Text("All caught up").font(Theme.title(24))
                Text("Nothing is due. Puzzles come back on a schedule: 1, 3, 7, 16, then 35 days after you solve them.")
                    .font(.system(size: 15)).foregroundStyle(Theme.muted)
                Button("Practise anyway") { startSession() }.buttonStyle(SecondaryStyle(primary: true))
            }
        }
    }
}

/// "What is your opponent threatening?" from positions where you missed a threat.
struct ThreatSpotterView: View {
    @EnvironmentObject private var store: AppStore
    @State private var ids: [String] = []
    @State private var index = 0
    @State private var result: Bool?
    @State private var tries = 0
    @State private var score = 0

    var body: some View {
        VStack(spacing: 10) {
            ScreenHeader(label: "THREAT SPOTTER", title: "What do they threaten?").padding(.horizontal, 16)
            if index < ids.count, let c = store.cards[ids[index]], let r = store.reports[c.game], let threat = r.moves[c.ply].threat,
               let passed = r.position(before: c.ply).passed() {
                let t = Move(uci: threat)!
                BoardView(position: passed, flipped: !r.playedWhite, movable: result == nil,
                          arrows: result == nil ? [] : [BoardArrow(from: t.from, to: t.to, color: Theme.red.opacity(0.85))]) { m in
                    let ok = m.uci == threat || (m.to == t.to && passed[m.from]?.kind == passed[t.from]?.kind)
                    tries += 1
                    if ok || tries >= 2 { result = ok; if ok { score += 1 }; store.grade(c.id, solved: ok && tries == 1) }
                }
                Group {
                    if let ok = result {
                        Text(ok ? "Yes: \(passed.san(t))." : "They threatened \(passed.san(t)).").font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(ok ? Theme.green : Theme.amber)
                        Text("In the game you played \(r.moves[c.ply].san) and missed it. Before every move, ask what their last move wants.")
                            .font(.system(size: 13.5)).foregroundStyle(Theme.muted)
                    } else {
                        Text(tries == 0 ? "Play your opponent's move: what are they threatening?" : "Not quite. One more try.")
                            .font(.system(size: 17, weight: .semibold)).foregroundStyle(tries == 0 ? .white : Theme.red)
                        Text("From your game vs \(String(r.oppRating)), \(r.ended.formatted(.dateTime.month(.abbreviated).day())).").font(.system(size: 13)).foregroundStyle(Theme.dim)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
                Spacer()
                if result != nil {
                    PrimaryButton(title: index + 1 < ids.count ? "Next position" : "Finish") { index += 1; result = nil; tries = 0 }
                        .padding(.horizontal, 16).padding(.bottom, 10)
                }
            } else {
                Card {
                    Text(ids.isEmpty ? "No threats to spot yet" : "Done: \(score) of \(ids.count)").font(Theme.title(22))
                    Text(ids.isEmpty ? "These come from games where a mistake of yours missed what the opponent was threatening. Stockfish adds them as it reviews your games."
                         : "Missed ones come back tomorrow.").font(.system(size: 15)).foregroundStyle(Theme.muted)
                }
                .padding(.horizontal, 16)
                Spacer()
            }
        }
        .background(Theme.bg)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            let due = store.dueThreats.map(\.id)
            ids = Array((due.isEmpty ? store.cards.values.filter { $0.kind == .threat }.sorted { $0.due < $1.due }.map(\.id) : due).prefix(5))
        }
    }
}

import SwiftUI

/// A puzzle built from one of your own mistakes.
struct Puzzle {
    let card: PuzzleCard
    let report: GameReport
    var move: MoveReview { report.moves[card.ply] }
    var position: Position { report.position(before: card.ply) }
    /// The checked solution, or the single move from the game review until that is ready.
    var line: PuzzleLine {
        if let l = card.line, !l.skip { return l }
        return PuzzleLine(moves: [move.best], accept: [[move.best] + (move.altClose && move.alt != nil ? [move.alt!] : [])])
    }
    var context: String {
        if report.timeClass.hasPrefix("coach") {
            return "Against Stockfish \(String(report.oppRating)) · \(report.ended.formatted(.dateTime.month(.abbreviated).day())) · \(report.moveNumber(card.ply)) you played \(move.san)"
        }
        return "\(report.result == "win" ? "Won" : report.result == "draw" ? "Drew" : "Lost") vs \(report.oppRating) · \(report.ended.formatted(.dateTime.month(.abbreviated).day())) · \(report.moveNumber(card.ply)) you played \(move.san)"
    }
}

/// P3: full-bleed board with streak / solved / due flaps. Your session works through due puzzles.
struct PuzzlesView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: Router

    @ObservedObject private var flow = SessionFlow.shared
    @State private var queue: [String] = []
    @State private var theme = ""            // "" is every theme
    @State private var current: Puzzle?
    @State private var board: Position = .start
    @State private var last: Move?
    @State private var misses = 0
    @State private var state: Phase = .solving
    @State private var arrows: [BoardArrow] = []
    @State private var started = false
    @State private var sessionDone = false

    @State private var step = 0              // which of your moves you're on
    @State private var otherAnswer = false   // solved with a different, equally good move
    @State private var triedGameMove = false

    enum Phase { case solving, wrong, replying, solved, revealed }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 5) {
                    SectionLabel(text: "FROM YOUR GAMES")
                    Text("Puzzles").font(Theme.title())
                }
                Spacer()
                themeMenu
                NavigationLink(value: Route.train) {
                    Label("Train", systemImage: "figure.strengthtraining.traditional").font(.app(size: 13, weight: .bold)).lineLimit(1).fixedSize().foregroundStyle(.white)
                        .padding(.horizontal, 12).padding(.vertical, 9).background(Theme.card, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16).padding(.top, 8)
            HStack {
                FlapStat(label: "STREAK", value: String(store.streak), width: 2)
                FlapStat(label: "SOLVED", value: String(store.solvedToday), width: 2)
                FlapStat(label: "DUE", value: String(store.dueToday), width: 2)
            }
            .padding(.vertical, 12)
            if let p = current {
                BoardView(position: board, lastMove: last, flipped: !p.report.playedWhite, movable: state == .solving || state == .wrong,
                          arrows: arrows, marks: hintSquare.map { [$0: Theme.amber.opacity(0.55)] } ?? [:]) { m in answer(m) }
                Text(p.context).font(.app(size: 12.5)).foregroundStyle(Theme.dim).lineLimit(1).minimumScaleFactor(0.8)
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
        .onChange(of: router.startSession) { _, go in if go { router.startSession = false; if theme.isEmpty { startSession() } else { theme = "" } } }
        .onChange(of: router.puzzleTheme) { _, t in if let t { router.puzzleTheme = nil; if theme == t { startSession() } else { theme = t } } }
        .onChange(of: theme) { _, _ in startSession() }
        .onChange(of: store.cards.count) { _, _ in if current == nil && !sessionDone { startSession() } }
    }

    private func matches(_ c: PuzzleCard) -> Bool { theme.isEmpty || (theme == Tactics.punish ? store.isGift(c) : c.line?.theme == theme) }

    /// Pick one kind of puzzle. Only the kinds you have are listed.
    private var themeMenu: some View {
        let gifts = store.giftCount
        return Menu {
            Picker("Theme", selection: $theme) {
                Text("All themes").tag("")
                if gifts > 0 { Text("\(Tactics.punish) (\(gifts))").tag(Tactics.punish) }
                ForEach(store.themeCounts, id: \.name) { Text("\($0.name) (\($0.count))").tag($0.name) }
            }
        } label: {
            Label(theme.isEmpty ? "Theme" : theme, systemImage: "line.3.horizontal.decrease").font(.app(size: 13, weight: .bold)).lineLimit(1)
                .foregroundStyle(theme.isEmpty ? .white : Theme.amber)
                .padding(.horizontal, 12).padding(.vertical, 9).background(Theme.card, in: Capsule())
        }
    }

    private func startSession() {
        let size = flow.current == .puzzles ? SessionFlow.puzzles : 10
        sessionDone = false
        // Costliest mistakes first. Skip any whose solution isn't checked yet, if there are enough.
        let due = (theme.isEmpty ? store.duePuzzles : store.everyDuePuzzle).filter(matches), ready = due.filter { $0.line != nil }
        var ids = (ready.count >= 6 ? ready : due).prefix(size).map(\.id)
        if ids.count < 6 {
            // Top up with the puzzles you've found hardest, even if not due yet.
            let extra = store.cards.values.filter { $0.kind == .move && $0.line?.skip != true && !ids.contains($0.id) && matches($0) && store.report($0.game) != nil }
                .sorted { ($0.box, $0.due) < ($1.box, $1.due) }.prefix(6 - ids.count).map(\.id)
            ids += extra
        }
        queue = ids
        next()
    }

    private func next() {
        arrows = []; misses = 0; state = .solving; last = nil; hintSquare = nil; step = 0; otherAnswer = false; triedGameMove = false
        guard let id = queue.first, let c = store.cards[id], let r = store.report(c.game) else {
            if current != nil { sessionDone = true; store.markTrained(); flow.finished(.puzzles) }
            current = nil; return
        }
        queue.removeFirst()
        let p = Puzzle(card: c, report: r)
        current = p; board = p.position
        if c.ply > 0, let m = Move(uci: r.moves[c.ply - 1].uci) { last = m }
    }

    private func answer(_ m: Move) {
        guard let p = current, state == .solving || state == .wrong else { return }
        let l = p.line
        guard step < l.length else { return }
        let want = l.accept[step]
        let queen = Move(from: m.from, to: m.to, promo: .queen)
        let mv = !board.isLegal(m) && board.isLegal(queen) ? queen : m
        guard board.isLegal(mv) else { return }
        let after = board.played(mv)
        guard want.contains(mv.uci) || after.isCheckmate else {
            misses += 1; state = .wrong
            triedGameMove = step == 0 && mv.uci == p.move.uci
            if misses >= 2 { hintSquare = Move(uci: l.moves[step * 2])?.from }
            return   // the board slides the piece back
        }
        let onLine = mv.uci == l.moves[step * 2]
        board = after; last = mv; arrows = []; hintSquare = nil; triedGameMove = false
        if onLine, step + 1 < l.length, let reply = Move(uci: l.moves[step * 2 + 1]) {
            state = .replying
            Task {
                try? await Task.sleep(for: .milliseconds(600))
                guard state == .replying, current?.card.id == p.card.id else { return }
                board = board.played(reply); last = reply; step += 1; state = .solving
            }
            return
        }
        otherAnswer = !onLine
        store.grade(p.card.id, solved: misses == 0)
        state = .solved
    }

    /// "Show me": plays out the rest of the solution on the board.
    private func reveal(_ p: Puzzle) {
        store.grade(p.card.id, solved: false); state = .revealed; hintSquare = nil
        let rest = p.line.moves.dropFirst(step * 2)
        Task {
            for (i, u) in rest.enumerated() {
                guard state == .revealed, current?.card.id == p.card.id, let m = Move(uci: u), board.isLegal(m) else { return }
                if i % 2 == 0 { arrows = [BoardArrow(from: m.from, to: m.to)]; try? await Task.sleep(for: .milliseconds(700)) }
                guard state == .revealed, current?.card.id == p.card.id else { return }
                board = board.played(m); last = m; arrows = []
                try? await Task.sleep(for: .milliseconds(600))
            }
        }
    }

    private func solution(_ p: Puzzle) -> String {
        var q = p.position
        var out: [String] = []
        for (i, u) in p.line.moves.enumerated() {
            guard let m = Move(uci: u) else { break }
            let n = p.report.moveNumber(p.card.ply + i)
            out.append(i == 0 || q.whiteToMove ? "\(n) \(q.san(m))" : q.san(m))
            q = q.played(m)
        }
        return out.joined(separator: " ")
    }

    /// What the game move allowed, in winning chances.
    private func cost(_ p: Puzzle) -> String {
        let sign = p.report.playedWhite ? 1 : -1
        let a = Int(WinChance.of(sign * p.move.before).rounded()), b = Int(WinChance.of(sign * p.move.after).rounded())
        let next = p.card.ply + 1 < p.report.moves.count ? p.report.moves[p.card.ply + 1].bestSan : nil
        return "In the game you played \(p.move.san)\(next.map { ", which allows \($0)" } ?? ""). Your winning chances went from \(a)% to \(b)%."
    }
    @State private var hintSquare: Square?

    @ViewBuilder private func feedback(_ p: Puzzle) -> some View {
        switch state {
        case .solving, .replying:
            VStack(alignment: .leading, spacing: 6) {
                Text(step == 0 && state == .solving && theme == Tactics.punish && p.card.ply > 0 ? "They just played \(p.report.moves[p.card.ply - 1].san). Make them pay." : step == 0 && state == .solving ? "Find the best move for \(p.report.playedWhite ? "White" : "Black")." : state == .replying ? "Right. They answer…" : "Good. Now what?")
                    .font(.app(size: 17, weight: .semibold)).foregroundStyle(step == 0 && state == .solving ? .white : Theme.green)
                progress(p)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .wrong:
            VStack(alignment: .leading, spacing: 3) {
                Text(triedGameMove ? "That's what you played in the game." : "Not that one. Try again.").font(.app(size: 17, weight: .semibold)).foregroundStyle(Theme.red)
                if triedGameMove, p.card.ply + 1 < p.report.moves.count {
                    Text("It allows \(p.report.moves[p.card.ply + 1].bestSan). Look for something better.").font(.app(size: 14)).foregroundStyle(Theme.muted)
                }
                if misses >= 2, let h = hintSquare, let pc = board[h] {
                    Text("Hint: move your \(String(describing: pc.kind)) on \(h.name).").font(.app(size: 14)).foregroundStyle(Theme.amber)
                }
                progress(p)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .solved, .revealed:
            VStack(alignment: .leading, spacing: 4) {
                if !p.line.theme.isEmpty { SectionLabel(text: p.line.theme.uppercased()) }
                Text(state == .revealed ? "It'll come back tomorrow." : otherAnswer ? "Also good. The main line:" : misses == 0 ? "Solved." : "Got there. It'll come back tomorrow.")
                    .font(.app(size: 17, weight: .semibold)).foregroundStyle(state == .revealed ? Theme.amber : Theme.green)
                Text(solution(p)).font(.app(size: 14, weight: .semibold)).foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
                Text(cost(p)).font(.app(size: 13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// One bar per move you have to find.
    @ViewBuilder private func progress(_ p: Puzzle) -> some View {
        if p.line.length > 1 {
            HStack(spacing: 5) {
                ForEach(0..<p.line.length, id: \.self) { i in
                    Capsule().fill(i < step || (i == step && state == .replying) ? Theme.green : i == step ? Theme.amber : Theme.card2).frame(width: 26, height: 5)
                }
                Text("Move \(step + 1) of \(p.line.length)").font(.app(size: 12.5)).foregroundStyle(Theme.dim).padding(.leading, 4)
            }
            .accessibilityElement(children: .combine)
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
                Button("Show me") { reveal(p) }.buttonStyle(SecondaryStyle())
                Button("Skip") { queue.append(p.card.id); next() }.buttonStyle(SecondaryStyle())
            }
            .disabled(state == .replying)   // their move is on its way: you haven't seen the next question yet
        }
    }

    @ViewBuilder private var empty: some View {
        if sessionDone {
            Card {
                Text(flow.active ? "Puzzles done" : "Round done").font(Theme.title(24))
                Text("You solved \(store.solvedToday) today\(store.dueToday > 0 ? ", with \(store.dueToday) to go" : ". That's all of today's puzzles"). Your streak is \(store.streak) day\(store.streak == 1 ? "" : "s"). Puzzles you missed come back tomorrow.")
                    .font(.app(size: 15)).foregroundStyle(Theme.muted)
                if !flow.active {
                    NavigationLink(value: Route.threats) { Text("Spot threats next") }.buttonStyle(SecondaryStyle(primary: true))
                    Button(store.dueToday > 0 ? "Next round" : "Do extra") { startSession() }.buttonStyle(SecondaryStyle())
                }
            }
        } else if !store.cards.values.contains(where: { $0.kind == .move }) {
            Card {
                Text("No puzzles yet").font(Theme.title(24))
                Text(store.analysing != nil
                     ? "Stockfish is reviewing your games. Every mistake it finds becomes a puzzle here."
                     : "When Stockfish finds a mistake in your games, it turns up here as a puzzle. Play a game, then come back.")
                    .font(.app(size: 15)).foregroundStyle(Theme.muted)
                if let a = store.analysing { AnalysisProgress(done: a.done, total: a.total, current: a.current) }
            }
        } else {
            Card {
                Text("All caught up").font(Theme.title(24))
                Text("Nothing is due. Puzzles come back on a schedule: 1, 3, 7, 16, then 35 days after you solve them.")
                    .font(.app(size: 15)).foregroundStyle(Theme.muted)
                Button("Practice anyway") { startSession() }.buttonStyle(SecondaryStyle(primary: true))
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
            if index < ids.count, let c = store.cards[ids[index]], let r = store.report(c.game), let threat = r.moves[c.ply].threat,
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
                        Text(ok ? "Yes: \(passed.san(t))." : "They threatened \(passed.san(t)).").font(.app(size: 17, weight: .semibold))
                            .foregroundStyle(ok ? Theme.green : Theme.amber)
                        Text("In the game you played \(r.moves[c.ply].san) and missed it. Before every move, ask what their last move wants.")
                            .font(.app(size: 13.5)).foregroundStyle(Theme.muted)
                    } else {
                        Text(tries == 0 ? "Play your opponent's move: what are they threatening?" : "Not quite. One more try.")
                            .font(.app(size: 17, weight: .semibold)).foregroundStyle(tries == 0 ? .white : Theme.red)
                        Text("From your game vs \(String(r.oppRating)), \(r.ended.formatted(.dateTime.month(.abbreviated).day())).").font(.app(size: 13)).foregroundStyle(Theme.dim)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
                Spacer()
                if result != nil {
                    PrimaryButton(title: index + 1 < ids.count ? "Next position" : "Finish") {
                        index += 1; result = nil; tries = 0
                        if index == ids.count { store.markTrained(); SessionFlow.shared.finished(.threats) }
                    }
                        .padding(.horizontal, 16).padding(.bottom, 10)
                } else {
                    Button("Show me") { result = false; store.grade(c.id, solved: false) }.buttonStyle(SecondaryStyle())
                        .padding(.horizontal, 16).padding(.bottom, 10)
                }
            } else {
                Card {
                    Text(ids.isEmpty ? "No threats to spot yet" : "Done: \(score) of \(ids.count)").font(Theme.title(22))
                    Text(ids.isEmpty ? "These come from games where a mistake of yours missed what the opponent was threatening. Stockfish adds them as it reviews your games."
                         : "Missed ones come back tomorrow.").font(.app(size: 15)).foregroundStyle(Theme.muted)
                }
                .padding(.horizontal, 16)
                Spacer()
            }
        }
        .background(Theme.bg)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear {
            guard ids.isEmpty else { return }
            let due = store.dueThreats.map(\.id)
            ids = Array((due.isEmpty ? store.cards.values.filter { $0.kind == .threat }.sorted { $0.due < $1.due }.map(\.id) : due).prefix(SessionFlow.shared.current == .threats ? SessionFlow.threats : 5))
        }
    }
}

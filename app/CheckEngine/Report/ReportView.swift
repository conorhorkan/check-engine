import SwiftUI

extension GameReport {
    var title: String {
        let verb = result == "win" ? "Beat" : result == "draw" ? "Drew with" : "Lost to"
        return "\(verb) \(TodayModel.article(oppRating)) \(oppRating)"
    }
    var moveNumber: (Int) -> String {
        { ply in
            let white = (Position(fen: startFEN)?.whiteToMove ?? true) == (ply % 2 == 0)
            let n = ply / 2 + 1
            return white ? "\(n)." : "\(n)…"
        }
    }
    var myMoves: [MoveReview] { moves.filter(\.mine) }
    var elo: Int { oppRating }
}

func evalText(_ cp: Int, white: Bool = true) -> String {
    let v = white ? cp : -cp
    if abs(v) >= 9000 { let n = (10000 - abs(v)) / 10; return v > 0 ? "M\(max(1, n))" : "-M\(max(1, n))" }
    return String(format: "%+.1f", Double(v) / 100)
}

struct CategoryBadge: View {
    let category: Category
    var body: some View {
        Text(category.mark.isEmpty ? String(category.label.prefix(1)) : category.mark)
            .font(.app(size: 11, weight: .heavy)).foregroundStyle(.white)
            .frame(minWidth: 20, minHeight: 20).padding(.horizontal, 2)
            .background(category.color, in: RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel(category.label)
    }
}

struct ReportView: View {
    let id: String
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: Router
    @State private var replayPos: Position?
    @State private var replayMove: Move?
    @State private var replaying = false
    @State private var better = false          // the board shows the better move, not what yours allowed
    @State private var found: [String] = []    // their best answer, worked out here when the game ended on your move
    @State private var showMoves = false

    var body: some View {
        if let r = store.reports[id] {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ScreenHeader(label: "\(r.result.uppercased()) · \(r.timeClass.uppercased()) · \(r.ended.formatted(.dateTime.month(.abbreviated).day()))", title: r.title)
                    if let k = r.keyPly { keyMoment(r, k) } else { calmGame(r) }
                    HStack {
                        FlapStat(label: "ACCURACY", value: String(Int(r.accuracy.rounded())), delay: 0.1)
                        FlapStat(label: "THEIRS", value: String(Int(r.oppAccuracy.rounded())), delay: 0.3)
                        FlapStat(label: "BLUNDERS", value: String(r.blunders), width: 2, delay: 0.5)
                    }
                    .padding(.vertical, 12).background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
                    categories(r)
                    if let b = r.brilliantPly { brilliant(r, b) }
                    openingCheck(r)
                    goals(r)
                    training(r)
                    NavigationLink(value: Route.review(id, r.keyPly ?? 0)) {
                        Text("Review all \(r.moves.count) moves").font(.app(size: 16, weight: .bold)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(Theme.card2, in: RoundedRectangle(cornerRadius: 12))
                    }
                    Text("Accuracy uses Lichess's open formula, so it won't match Chess.com's number exactly.")
                        .font(.app(size: 12)).foregroundStyle(Theme.dim)
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .background(Theme.bg)
            .toolbar(.hidden, for: .navigationBar)
            .onAppear { if store.unread.remove(id) != nil { store.save() } }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                ScreenHeader(label: "REPORT", title: "Not ready yet")
                Card {
                    if store.unreviewable.contains(id) {
                        Text("That game was too short to review.").font(.app(size: 15)).foregroundStyle(Theme.muted)
                    } else if store.loading || store.analysing != nil {
                        Text("Stockfish is on it. The report opens here when it's ready.").font(.app(size: 15)).foregroundStyle(Theme.muted)
                        ProgressView().tint(Theme.green)
                    } else {
                        Text(store.loadError ?? "Chess.com hasn't listed this game yet. That can take a few minutes.").font(.app(size: 15)).foregroundStyle(Theme.muted)
                        Button("Try again") { Task { await store.refresh(); store.reviewFirst(id) } }.buttonStyle(SecondaryStyle(primary: true))
                    }
                }
                Spacer()
            }
            .padding(16).background(Theme.bg)
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private func categories(_ r: GameReport) -> some View {
        let shown: [Category] = [.brilliant, .great, .best, .excellent, .good, .book, .inaccuracy, .mistake, .blunder]
        let summary = [(Category.best, "best"), (.inaccuracy, "inaccurate"), (.mistake, "mistake"), (.blunder, "blunder")]
            .filter { r.count($0.0) > 0 }
            .map { c, w in "\(r.count(c)) \(w)\(r.count(c) > 1 && [.mistake, .blunder].contains(c) ? "s" : "")" }.joined(separator: " · ")
        return Card {
            Button { withAnimation(.easeOut(duration: 0.2)) { showMoves.toggle() } } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        SectionLabel(text: "YOUR MOVES")
                        if !showMoves { Text(summary.isEmpty ? "All sound" : summary).font(.app(size: 14, weight: .semibold)).foregroundStyle(.white) }
                    }
                    Spacer()
                    Image(systemName: "chevron.down").font(.app(size: 12, weight: .bold)).foregroundStyle(Theme.dim).rotationEffect(.degrees(showMoves ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityHint(showMoves ? "Hides the counts" : "Shows every kind of move")
            if showMoves {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(shown, id: \.self) { c in
                    HStack(spacing: 6) {
                        CategoryBadge(category: c)
                        Text(c.label).font(.app(size: 13, weight: .medium)).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                        Text("\(r.count(c))").font(.app(size: 14, weight: .bold).monospacedDigit()).foregroundStyle(r.count(c) == 0 ? Theme.dim : .white)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            }
        }
    }

    private func brilliant(_ r: GameReport, _ ply: Int) -> some View {
        NavigationLink(value: Route.review(id, ply)) {
            HStack(spacing: 12) {
                Text("!!").font(.app(size: 18, weight: .heavy)).foregroundStyle(.white)
                    .frame(width: 40, height: 40).background(Category.brilliant.color, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Brilliant move").font(.app(size: 16, weight: .bold)).foregroundStyle(.white)
                    Text("\(r.moveNumber(ply)) \(r.moves[ply].san): you gave up material and it was the right call.")
                        .font(.app(size: 13)).foregroundStyle(Theme.winInk)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(Theme.winInk)
            }
            .padding(14).background(Category.brilliant.color.opacity(0.22), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Category.brilliant.color.opacity(0.6)))
        }
        .buttonStyle(.plain)
    }

    /// The move that cost the most: what it allowed, why that matters, and what was better.
    private func keyMoment(_ r: GameReport, _ k: Int) -> some View {
        let m = r.moves[k], before = r.position(before: k), after = r.position(before: k + 1)
        let line = answer(r, k), why = Why.explain(r, ply: k, line: line)
        let sign = r.playedWhite ? 1 : -1
        let a = Int(WinChance.of(sign * m.before).rounded()), b = Int(WinChance.of(sign * m.after).rounded())
        let arrow = better ? Move(uci: m.best).map { BoardArrow(from: $0.from, to: $0.to) } : why.reply.flatMap { Move(uci: $0) }.map { BoardArrow(from: $0.from, to: $0.to, color: Theme.red.opacity(0.85)) }
        return Card {
            SectionLabel(text: "KEY MOMENT · \(r.moveNumber(k)) \(m.san)\(m.category.mark)")
            BoardView(position: replayPos ?? (better ? before : after), lastMove: replayPos != nil ? replayMove : better ? nil : Move(uci: m.uci), flipped: !r.playedWhite,
                      arrows: replayPos == nil ? [arrow].compactMap { $0 } : [])
                .clipShape(RoundedRectangle(cornerRadius: 6))
            Text(better ? "Better was \(m.bestSan)." : why.reason).font(.app(size: 17, weight: .semibold)).foregroundStyle(better ? Theme.green : .white)
                .fixedSize(horizontal: false, vertical: true)
            Text(better ? "It keeps your winning chances at \(a)%. After \(m.san) they were \(b)%."
                 : "Your winning chances went from \(a)% to \(b)%.\(whatTheyDid(r, k, why))")
                .font(.app(size: 13.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(replaying ? "Playing…" : better ? "What it allowed" : "Show the better move") {
                    let b = !better
                    better = b
                    Task { await replay(b ? m.bestLine : line, from: b ? before : after) }
                }
                .buttonStyle(SecondaryStyle()).disabled(replaying)
                NavigationLink(value: Route.playOut(fen: before.fen, elo: r.oppRating, white: r.playedWhite, title: "From \(r.moveNumber(k)) vs \(String(r.oppRating))")) {
                    Text("Play it out")
                }
                .buttonStyle(SecondaryStyle(primary: true))
            }
            Text("Play it out: you take over at this moment and Stockfish plays the rest as a \(String(r.oppRating)).")
                .font(.app(size: 12)).foregroundStyle(Theme.dim)
        }
        .task(id: id) {
            guard line.isEmpty, !after.legalMoves().isEmpty else { return }
            found = await Stockfish.shared.search(fen: after.fen, depth: Analyzer.depth, urgent: true).best?.pv ?? []
        }
    }

    /// Stockfish's line after your move. The review already has it unless the game ended there.
    private func answer(_ r: GameReport, _ k: Int) -> [String] {
        k + 1 < r.moves.count ? r.answer(to: k) : found
    }
    private func whatTheyDid(_ r: GameReport, _ k: Int, _ w: Why) -> String {
        guard let u = w.reply, k + 1 < r.moves.count else { return "" }
        let n = r.moves[k + 1]
        return n.uci == u ? " They found it." : " They played \(n.san) instead."
    }

    private func replay(_ line: [String], from start: Position) async {
        replaying = true
        defer { replayPos = nil; replayMove = nil; replaying = false }
        var p = start
        replayPos = p
        for u in line.prefix(6) {
            try? await Task.sleep(for: .milliseconds(700))
            guard let mv = Move(uci: u), p.isLegal(mv) else { break }
            p = p.played(mv); replayPos = p; replayMove = mv
        }
        try? await Task.sleep(for: .seconds(1.6))
    }

    private func calmGame(_ r: GameReport) -> some View {
        Card {
            SectionLabel(text: "KEY MOMENT")
            Text("No big swings from you in this one: every move kept your chances within 8%.").font(.app(size: 14)).foregroundStyle(.white)
        }
    }

    @ViewBuilder private func openingCheck(_ r: GameReport) -> some View {
        if let name = r.opening {
            let dev = store.book?.deviation(in: r)
            Card {
                SectionLabel(text: "OPENING")
                Text(name).font(.app(size: 16, weight: .semibold)).foregroundStyle(.white)
                if let d = dev {
                    Text("You left your book at \(r.moveNumber(d.ply)) \(d.played). The book plays **\(d.book)** here.")
                        .font(.app(size: 14)).foregroundStyle(Theme.muted)
                    Button("Practice this line") { router.tab = .openings; OpeningFocus.shared.show(r.moves.prefix(d.ply).map(\.uci), white: r.playedWhite) }
                        .buttonStyle(SecondaryStyle())
                } else if let b = store.book, b.starter != true {
                    Text("You stayed in your book as long as it goes.").font(.app(size: 14)).foregroundStyle(Theme.muted)
                } else {
                    Text("Your openings book is still being built.").font(.app(size: 14)).foregroundStyle(Theme.dim)
                }
            }
        }
    }

    private func goals(_ r: GameReport) -> some View {
        let g = Goals.current(store)
        return Card {
            SectionLabel(text: "AGAINST YOUR GOALS")
            goalRow("Blunders", value: "\(r.blunders)", goal: g.map { String(format: "%.1f", $0.blunders.goal) }, good: g.map { Double(r.blunders) <= $0.blunders.goal })
            if let c = r.clockUsed {
                goalRow("Clock used", value: "\(Int((c * 100).rounded()))%", goal: g.map { "\(Int($0.clock.goal))%" }, good: g.map { (c * 100).rounded() >= $0.clock.goal })
            }
            goalRow("Lost from better", value: r.lostFromBetter ? "Yes" : "No", goal: "No", good: !r.lostFromBetter)
        }
    }

    private func goalRow(_ name: String, value: String, goal: String?, good: Bool?) -> some View {
        HStack {
            Text(name).font(.app(size: 14)).foregroundStyle(Theme.muted)
            Spacer()
            Text(value).font(.app(size: 15, weight: .bold).monospacedDigit()).foregroundStyle(good == nil ? .white : good! ? Theme.green : Theme.red)
            if let goal { Text("goal \(goal)").font(.app(size: 12)).foregroundStyle(Theme.dim).frame(width: 64, alignment: .trailing) }
        }
        .accessibilityElement(children: .combine)
    }

    private func training(_ r: GameReport) -> some View {
        let n = store.cards.values.filter { $0.game == id }.count
        return HStack(spacing: 8) {
            Image(systemName: n > 0 ? "plus.circle.fill" : "checkmark.circle.fill").foregroundStyle(Theme.green)
            Text(n > 0 ? "Added \(n) position\(n == 1 ? "" : "s") from this game to your puzzles." : "Nothing from this game needed adding to your puzzles.")
                .font(.app(size: 13.5)).foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 2)
    }
}

struct SecondaryStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled
    init(primary: Bool = false) { self.primary = primary }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.app(size: 14, weight: .bold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 8)
            .frame(maxWidth: .infinity).padding(.vertical, 11)
            .background(primary ? Theme.green : Theme.card2, in: RoundedRectangle(cornerRadius: 10))
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
    }
}

/// Which opening position the Openings tab should show next (set from reports).
@MainActor final class OpeningFocus: ObservableObject {
    static let shared = OpeningFocus()
    @Published var wanted: Line?
    struct Line: Equatable { let line: [String]; let white: Bool }
    func show(_ line: [String], white: Bool) { wanted = Line(line: line, white: white) }
}

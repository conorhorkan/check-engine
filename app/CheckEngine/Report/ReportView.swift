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
            .font(.system(size: 11, weight: .heavy)).foregroundStyle(.white)
            .frame(minWidth: 20, minHeight: 20).padding(.horizontal, 2)
            .background(category.color, in: RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel(category.label)
    }
}

struct ReportView: View {
    let id: String
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: Router
    @State private var replayPly: Int?
    @State private var replayPos: Position?
    @State private var replaying = false

    var body: some View {
        if let r = store.reports[id] {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ScreenHeader(label: "\(r.result.uppercased()) · \(r.timeClass.uppercased()) · \(r.ended.formatted(.dateTime.month(.abbreviated).day()))", title: r.title)
                    HStack {
                        FlapStat(label: "ACCURACY", value: String(Int(r.accuracy.rounded())), delay: 0.1)
                        FlapStat(label: "THEIRS", value: String(Int(r.oppAccuracy.rounded())), delay: 0.3)
                        FlapStat(label: "BLUNDERS", value: String(r.blunders), width: 2, delay: 0.5)
                    }
                    .padding(.vertical, 12).background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
                    categories(r)
                    if let b = r.brilliantPly { brilliant(r, b) }
                    if let k = r.keyPly { keyMoment(r, k) } else { calmGame(r) }
                    openingCheck(r)
                    goals(r)
                    training(r)
                    NavigationLink(value: Route.review(id, r.keyPly ?? 0)) {
                        Text("Review all \(r.moves.count) moves").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                            .background(Theme.card2, in: RoundedRectangle(cornerRadius: 12))
                    }
                    Text("Accuracy uses Lichess's open formula, so it won't match Chess.com's number exactly.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .background(Theme.bg)
            .toolbar(.hidden, for: .navigationBar)
            .onAppear { if store.unread.remove(id) != nil { store.save() } }
        } else {
            VStack { ScreenHeader(label: "REPORT", title: "Not ready"); Spacer() }.padding(16).background(Theme.bg)
                .toolbar(.hidden, for: .navigationBar)
        }
    }

    private func categories(_ r: GameReport) -> some View {
        let shown: [Category] = [.brilliant, .great, .best, .excellent, .good, .book, .inaccuracy, .mistake, .blunder]
        return Card {
            SectionLabel(text: "YOUR MOVES")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                ForEach(shown, id: \.self) { c in
                    HStack(spacing: 6) {
                        CategoryBadge(category: c)
                        Text(c.label).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.8)
                        Spacer(minLength: 0)
                        Text("\(r.count(c))").font(.system(size: 14, weight: .bold).monospacedDigit()).foregroundStyle(r.count(c) == 0 ? Theme.dim : .white)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func brilliant(_ r: GameReport, _ ply: Int) -> some View {
        NavigationLink(value: Route.review(id, ply)) {
            HStack(spacing: 12) {
                Text("!!").font(.system(size: 18, weight: .heavy)).foregroundStyle(.white)
                    .frame(width: 40, height: 40).background(Category.brilliant.color, in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Brilliant move").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                    Text("\(r.moveNumber(ply)) \(r.moves[ply].san): you gave up material and it was the right call.")
                        .font(.system(size: 13)).foregroundStyle(Theme.winInk)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(Theme.winInk)
            }
            .padding(14).background(Category.brilliant.color.opacity(0.22), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Category.brilliant.color.opacity(0.6)))
        }
        .buttonStyle(.plain)
    }

    private func keyMoment(_ r: GameReport, _ k: Int) -> some View {
        let m = r.moves[k]
        let before = r.position(before: k)
        let after = r.position(before: k + 1)
        let mySign = r.playedWhite ? 1 : -1
        let shown = replayPos ?? before
        return Card {
            SectionLabel(text: "KEY MOMENT · \(r.moveNumber(k)) \(m.san)")
            BoardView(position: shown, lastMove: replayPos == nil ? nil : nil, flipped: !r.playedWhite,
                      arrows: replayPos == nil ? [BoardArrow(from: Move(uci: m.uci)!.from, to: Move(uci: m.uci)!.to, color: Theme.red.opacity(0.85)),
                                                  BoardArrow(from: Move(uci: m.best)!.from, to: Move(uci: m.best)!.to)].filter { _ in m.uci != m.best } : [])
                .clipShape(RoundedRectangle(cornerRadius: 6))
            Text("You played **\(m.san)** \(m.category.mark) (\(evalText(mySign * m.before)) → \(evalText(mySign * m.after))). Best was **\(m.bestSan)**.")
                .font(.system(size: 14)).foregroundStyle(.white)
            if after.inCheck || r.moves.count > k + 1 {
                Text("This was the biggest swing of the game for you.").font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            HStack(spacing: 8) {
                Button(replaying ? "Playing…" : "Show the better line") { Task { await replay(r, k) } }
                    .buttonStyle(SecondaryStyle()).disabled(replaying)
                NavigationLink(value: Route.playOut(fen: before.fen, elo: r.oppRating, white: r.playedWhite, title: "From \(r.moveNumber(k)) vs \(String(r.oppRating))")) {
                    Text("Play it out")
                }
                .buttonStyle(SecondaryStyle(primary: true))
            }
            Text("Play it out: you take over at this moment and Stockfish plays the rest as a \(String(r.oppRating)).")
                .font(.system(size: 12)).foregroundStyle(Theme.dim)
        }
    }

    private func replay(_ r: GameReport, _ k: Int) async {
        replaying = true
        var p = r.position(before: k)
        replayPos = p
        for u in r.moves[k].bestLine.prefix(6) {
            try? await Task.sleep(for: .milliseconds(700))
            guard let mv = Move(uci: u), p.isLegal(mv) else { break }
            p = p.played(mv); replayPos = p
        }
        try? await Task.sleep(for: .seconds(1.6))
        replayPos = nil; replaying = false
    }

    private func calmGame(_ r: GameReport) -> some View {
        Card {
            SectionLabel(text: "KEY MOMENT")
            Text("No big swings from you in this one: every move kept your chances within 8%.").font(.system(size: 14)).foregroundStyle(.white)
        }
    }

    @ViewBuilder private func openingCheck(_ r: GameReport) -> some View {
        if let name = r.opening {
            let dev = store.book?.deviation(in: r)
            Card {
                SectionLabel(text: "OPENING")
                Text(name).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                if let d = dev {
                    Text("You left your book at \(r.moveNumber(d.ply)) \(d.played). The book plays **\(d.book)** here.")
                        .font(.system(size: 14)).foregroundStyle(Theme.muted)
                    Button("Practise this line") { router.tab = .openings; OpeningFocus.shared.epd = d.epd }
                        .buttonStyle(SecondaryStyle())
                } else if store.book != nil {
                    Text("You stayed in your book as long as it goes.").font(.system(size: 14)).foregroundStyle(Theme.muted)
                } else {
                    Text("Your openings book is still being built.").font(.system(size: 14)).foregroundStyle(Theme.dim)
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
                goalRow("Clock used", value: "\(Int((c * 100).rounded()))%", goal: g.map { "\(Int($0.clock.goal))%" }, good: g.map { c * 100 >= $0.clock.goal })
            }
            goalRow("Lost from better", value: r.lostFromBetter ? "Yes" : "No", goal: "No", good: !r.lostFromBetter)
        }
    }

    private func goalRow(_ name: String, value: String, goal: String?, good: Bool?) -> some View {
        HStack {
            Text(name).font(.system(size: 14)).foregroundStyle(Theme.muted)
            Spacer()
            Text(value).font(.system(size: 15, weight: .bold).monospacedDigit()).foregroundStyle(good == nil ? .white : good! ? Theme.green : Theme.red)
            if let goal { Text("goal \(goal)").font(.system(size: 12)).foregroundStyle(Theme.dim).frame(width: 64, alignment: .trailing) }
        }
        .accessibilityElement(children: .combine)
    }

    private func training(_ r: GameReport) -> some View {
        let n = store.cards.values.filter { $0.game == id }.count
        return HStack(spacing: 8) {
            Image(systemName: n > 0 ? "plus.circle.fill" : "checkmark.circle.fill").foregroundStyle(Theme.green)
            Text(n > 0 ? "Added \(n) position\(n == 1 ? "" : "s") from this game to your puzzles." : "Nothing from this game needed adding to your puzzles.")
                .font(.system(size: 13.5)).foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 2)
    }
}

struct SecondaryStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled
    init(primary: Bool = false) { self.primary = primary }
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
            .frame(maxWidth: .infinity).padding(.vertical, 11)
            .background(primary ? Theme.green : Theme.card2, in: RoundedRectangle(cornerRadius: 10))
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
    }
}

/// Which opening position the Openings tab should show next (set from reports).
@MainActor final class OpeningFocus: ObservableObject {
    static let shared = OpeningFocus()
    @Published var epd: String?
}

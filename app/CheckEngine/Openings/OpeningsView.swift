import SwiftUI

/// Combined layout: pinned board + practice bar, fix rail, grouped opening list.
/// Opponent replies play automatically (most likely by your games, then masters).
struct OpeningsView: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject private var focus = OpeningFocus.shared
    @AppStorage("autoReply") private var autoReply = true

    @State private var white = true
    @State private var line: [Move] = []
    @State private var practice = false
    @State private var misses = 0
    @State private var message: String?
    @State private var expanded: String?
    @State private var replyTask: Task<Void, Never>?
    @State private var askClaude = false

    private var pos: Position { line.reduce(Position.start) { $0.played($1) } }
    private var node: OpeningBook.Node? { store.book?.node(white, pos.epd) }
    private var name: String? {
        var p = Position.start, n: String? = nil
        if let x = OpeningNames.name(p) { n = x }
        for m in line { p = p.played(m); if let x = OpeningNames.name(p) { n = x } }
        return n
    }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 8)
            BoardView(position: pos, lastMove: line.last, flipped: !white, movable: true) { m in userMove(m) }
            practiceBar.padding(.horizontal, 16).padding(.top, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    crumbs
                    if let n = node, n.myTurn { candidates(n) } else if let n = node { replies(n) }
                    if let b = store.book {
                        if !b.fixes.filter({ $0.white == white }).isEmpty { fixRail(b) }
                        list(b)
                    } else { building }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
        }
        .background(Theme.bg)
        .onAppear { applyFocus() }
        .onChange(of: focus.epd) { _, _ in applyFocus() }
        .onChange(of: white) { _, _ in reset() }
        .sheet(isPresented: $askClaude) { AskClaudeSheet(position: pos, line: line, opening: name, node: node, playingWhite: white) }
    }

    // MARK: pieces

    private var header: some View {
        HStack(alignment: .bottom) {
            VStack(alignment: .leading, spacing: 5) {
                SectionLabel(text: name?.uppercased() ?? "YOUR REPERTOIRE")
                    .lineLimit(1)
                Text("Openings").font(Theme.title())
            }
            Spacer()
            Picker("Colour", selection: $white) { Text("White").tag(true); Text("Black").tag(false) }
                .pickerStyle(.segmented).frame(width: 150)
        }
    }

    private var practiceBar: some View {
        HStack(spacing: 8) {
            Button { practice.toggle(); misses = 0; message = practice ? "Practice: play the book move each time." : nil; if practice { reset() } } label: {
                Label(practice ? "Stop practice" : "Practice this line", systemImage: practice ? "stop.fill" : "play.fill")
                    .font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background(practice ? Theme.red.opacity(0.8) : Theme.green, in: RoundedRectangle(cornerRadius: 10))
            }
            Button { back() } label: { Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 38) }
                .buttonStyle(.plain).foregroundStyle(.white).background(Theme.card2, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel("Back one move")
            Button { askClaude = true } label: { Image(systemName: "sparkles").frame(width: 44, height: 38) }
                .buttonStyle(.plain).foregroundStyle(Theme.amber).background(Theme.card2, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel("Ask Claude about this position")
        }
        .overlay(alignment: .bottomLeading) { EmptyView() }
    }

    @ViewBuilder private var crumbs: some View {
        if let msg = message {
            Text(msg).font(.system(size: 14, weight: .semibold)).foregroundStyle(msg.hasPrefix("✓") ? Theme.green : msg.hasPrefix("✗") ? Theme.red : Theme.muted)
        }
        if !line.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Button("Start") { setLine([]) }.font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.muted)
                    ForEach(Array(sans().enumerated()), id: \.offset) { i, s in
                        Button { setLine(Array(line.prefix(i + 1))) } label: {
                            Text((i % 2 == 0 ? "\(i / 2 + 1)." : "") + s).font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white).padding(.horizontal, 8).padding(.vertical, 5)
                                .background(i == line.count - 1 ? Theme.card2 : Theme.card, in: Capsule())
                        }
                    }
                }
            }
        }
    }

    private func sans() -> [String] {
        var p = Position.start
        return line.map { m in defer { p = p.played(m) }; return p.san(m) }
    }

    private func candidates(_ n: OpeningBook.Node) -> some View {
        Card {
            HStack {
                SectionLabel(text: "YOUR MOVE · \(n.games) GAMES HERE")
                Spacer()
                Text("MASTERS").font(.system(size: 10, weight: .heavy)).foregroundStyle(Theme.dim).frame(width: 58, alignment: .trailing)
                Text("YOU").font(.system(size: 10, weight: .heavy)).foregroundStyle(Theme.dim).frame(width: 70, alignment: .trailing)
            }
            ForEach(n.cands.filter { $0.book || $0.mine > 0 || ($0.masters ?? 0) >= 5 }.prefix(5), id: \.uci) { c in
                Button { if !practice, let m = Move(uci: c.uci) { userMove(m) } } label: {
                    HStack {
                        Text(c.book ? "★" : " ").foregroundStyle(Theme.amber).frame(width: 14)
                        Text(c.san).font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                        if let e = c.eval { Text(evalText(e, white: pos.whiteToMove)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.dim) }
                        Spacer()
                        Text(c.masters.map { "\(Int($0.rounded()))%" } ?? "–").font(.system(size: 14).monospacedDigit()).foregroundStyle(Theme.muted).frame(width: 58, alignment: .trailing)
                        Text(c.mine > 0 ? "\(c.mine) · \(Int((c.myScore ?? 0).rounded()))%" : "–").font(.system(size: 14).monospacedDigit())
                            .foregroundStyle(c.mine == 0 ? Theme.dim : (c.myScore ?? 0) >= 50 ? Theme.green : Theme.red).frame(width: 70, alignment: .trailing)
                    }
                    .padding(.vertical, 3).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(practice)
            }
            if let b = n.bookMove {
                Text(practice ? "Practice: find the ★ move." : "★ \(b.san) is your book move here\(b.mine >= 5 && n.cands.max(by: { $0.mine < $1.mine })?.uci == b.uci ? ": your habit, and it's sound." : ".")")
                    .font(.system(size: 12.5)).foregroundStyle(Theme.dim)
            }
        }
    }

    private func replies(_ n: OpeningBook.Node) -> some View {
        Card {
            SectionLabel(text: "\(white ? "BLACK" : "WHITE") USUALLY PLAYS")
            HStack(spacing: 6) {
                ForEach(n.cands.sorted { ($0.mine, $0.masters ?? 0) > ($1.mine, $1.masters ?? 0) }.prefix(4), id: \.uci) { c in
                    Button { if let m = Move(uci: c.uci) { replyTask?.cancel(); line.append(m) } } label: {
                        VStack(spacing: 2) {
                            Text(c.san).font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                            Text(c.mine > 0 ? "you met \(c.mine)×" : c.masters.map { "masters \(Int($0))%" } ?? "").font(.system(size: 11)).foregroundStyle(Theme.dim)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 8).background(Theme.card2, in: RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func fixRail(_ b: OpeningBook) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "FIX FIRST")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(b.fixes.filter { $0.white == white }) { f in
                        Button { practice = false; setLine(f.line.compactMap { Move(uci: $0) }); message = "You play \(f.played) here; the book plays \(f.book)." } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(f.name.map(OpeningNames.family) ?? "Your line").font(.system(size: 12, weight: .heavy)).foregroundStyle(Theme.amber).lineLimit(1)
                                Text("Play \(f.book), not \(f.played)").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                                Text(movesText(f.lineSan)).font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
                                Text("\(f.games) games · costs ~\(String(format: "%.1f", Double(f.loss) / 100))").font(.system(size: 11.5)).foregroundStyle(Theme.dim)
                            }
                            .frame(width: 210, alignment: .leading).padding(12)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.amber.opacity(0.35)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func movesText(_ sans: [String]) -> String {
        sans.enumerated().map { i, s in i % 2 == 0 ? "\(i / 2 + 1).\(s)" : s }.joined(separator: " ")
    }

    private func list(_ b: OpeningBook) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "YOUR OPENINGS AS \(white ? "WHITE" : "BLACK")")
            VStack(spacing: 0) {
                let os = b.openings.filter { $0.white == white }
                if os.isEmpty { Text("Not enough games yet.").font(.system(size: 14)).foregroundStyle(Theme.dim).padding(14) }
                ForEach(Array(os.enumerated()), id: \.element.id) { i, o in
                    if i > 0 { Divider().overlay(Theme.line) }
                    Button {
                        practice = false
                        expanded = expanded == o.id ? nil : o.id
                        Task { await play(o.line.compactMap { Move(uci: $0) }) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(o.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).multilineTextAlignment(.leading)
                                Text("\(o.won)–\(o.lost)–\(o.drawn) · \(o.games) games").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            Text("\(Int(o.score.rounded()))%").font(.system(size: 15, weight: .bold).monospacedDigit())
                                .foregroundStyle(o.score >= 50 ? Theme.green : o.score < 40 ? Theme.red : Theme.amber)
                            Image(systemName: expanded == o.id ? "chevron.up" : "chevron.down").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.dim)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 11).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if expanded == o.id { tree(from: o.line).padding(.horizontal, 14).padding(.bottom, 10) }
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            Text(b.mastersCovered > 0 ? "Book: best-scoring master move (Lichess masters database), checked by Stockfish. Built \(b.built.formatted(.relative(presentation: .named)))."
                 : "Book: Stockfish's choices (master statistics weren't available). Built \(b.built.formatted(.relative(presentation: .named))).")
                .font(.system(size: 11.5)).foregroundStyle(Theme.dim)
            Button("Rebuild book") { Task { await store.buildBook() } }.font(.system(size: 13, weight: .semibold)).disabled(store.bookProgress != nil)
        }
    }

    /// The book continuation after a named opening: your move, their likely reply, repeated.
    private func tree(from uci: [String]) -> some View {
        var p = uci.compactMap { Move(uci: $0) }.reduce(Position.start) { $0.played($1) }
        var steps: [(String, Bool)] = []
        for _ in 0..<8 {
            guard let n = store.book?.node(white, p.epd), let c = n.myTurn ? n.bookMove : n.likelyReply, let m = Move(uci: c.uci) else { break }
            steps.append((c.san, n.myTurn)); p = p.played(m)
        }
        return VStack(alignment: .leading, spacing: 6) {
            if steps.isEmpty { Text("Your games leave the book here.").font(.system(size: 13)).foregroundStyle(Theme.dim) }
            else {
                Text("Book continues").font(.system(size: 11, weight: .heavy)).foregroundStyle(Theme.dim)
                FlowRow(items: steps.map { ($0.1 ? "★ " : "") + $0.0 }, mine: steps.map(\.1))
            }
        }
    }

    @ViewBuilder private var building: some View {
        Card {
            Text("Building your book").font(Theme.title(22))
            Text("Check Engine walks your games against Lichess's masters database and Stockfish. It starts once your recent games are reviewed.")
                .font(.system(size: 14)).foregroundStyle(Theme.muted)
            if let p = store.bookProgress { ProgressView(value: p).tint(Theme.green) }
            else if let a = store.analysing { AnalysisProgress(done: a.done, total: a.total, current: a.current) }
        }
    }

    // MARK: moves

    private func reset() { replyTask?.cancel(); line = []; misses = 0; Task { await autoReplyIfNeeded() } }

    private func setLine(_ l: [Move]) { replyTask?.cancel(); line = l }   // crumb/fix navigation never auto-plays

    private func back() {
        replyTask?.cancel()
        guard !line.isEmpty else { return }
        line.removeLast()
        if !line.isEmpty && pos.whiteToMove != white { line.removeLast() }
    }

    private func play(_ moves: [Move]) async {
        replyTask?.cancel(); line = []
        for m in moves { try? await Task.sleep(for: .milliseconds(220)); line.append(m) }
    }

    private func applyFocus() {
        guard let epd = focus.epd, let b = store.book else { return }
        focus.epd = nil
        for w in [true, false] {
            if let k = b.nodes.first(where: { $0.value.epd == epd && $0.value.white == w })?.value,
               let fix = b.fixes.first(where: { $0.epd == k.epd }) {
                white = w; setLine(fix.line.compactMap { Move(uci: $0) }); practice = true; return
            }
        }
        // Not a fix: find the line through any game tree node.
        if let f = b.fixes.first { white = f.white }
    }

    private func userMove(_ m: Move) {
        let here = pos
        guard here.isLegal(m) || here.isLegal(Move(from: m.from, to: m.to, promo: .queen)) else { return }
        let mv = here.isLegal(m) ? m : Move(from: m.from, to: m.to, promo: .queen)
        if practice, here.whiteToMove == white, let n = node, let b = n.bookMove {
            if mv.uci != b.uci {
                misses += 1
                message = misses >= 2 ? "✗ Not the book move. Hint: it's \(here[Move(uci: b.uci)!.from].map { String(describing: $0.kind) } ?? "a piece") from \(Move(uci: b.uci)!.from.name)." : "✗ Not the book move. Try again."
                return   // the board slides the piece back
            }
            misses = 0; message = "✓ \(b.san)"
        } else if practice, node == nil || node?.bookMove == nil {
            message = "End of your book for this line."
        }
        line.append(mv)
        Task { await autoReplyIfNeeded() }
    }

    private func autoReplyIfNeeded() async {
        guard autoReply, pos.whiteToMove != white else { return }
        let k = line.count
        replyTask = Task {
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, line.count == k, let n = node, let c = n.likelyReply, let m = Move(uci: c.uci), pos.isLegal(m) else { return }
            line.append(m)
            if practice && node?.bookMove == nil { message = "End of your book for this line. Well played." }
        }
    }
}

/// Wrapping row of move chips.
struct FlowRow: View {
    let items: [String]
    let mine: [Bool]
    var body: some View {
        let rows = stride(from: 0, to: items.count, by: 4).map { Array(items.indices[$0..<min($0 + 4, items.count)]) }
        VStack(alignment: .leading, spacing: 6) {
            ForEach(rows, id: \.self) { r in
                HStack(spacing: 6) {
                    ForEach(r, id: \.self) { i in
                        Text(items[i]).font(.system(size: 13, weight: .semibold)).foregroundStyle(mine[i] ? Theme.amber : Theme.muted)
                            .padding(.horizontal, 8).padding(.vertical, 4).background(Theme.card2, in: Capsule())
                    }
                }
            }
        }
    }
}

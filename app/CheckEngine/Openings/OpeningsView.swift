import SwiftUI

/// Combined layout: pinned board + practice bar, fix rail, grouped opening list.
/// Opponent replies play automatically: the usual one when you browse, a mix of them when you practise.
struct OpeningsView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: Router
    @Environment(\.dynamicTypeSize) private var type
    @ObservedObject private var flow = SessionFlow.shared
    @ObservedObject private var focus = OpeningFocus.shared
    @AppStorage("autoReply") private var autoReply = true

    @State private var white = true
    @State private var line: [Move] = []
    @State private var practice = false
    @State private var misses = 0
    @State private var message: String?
    @State private var replyTask: Task<Void, Never>?
    @State private var askClaude = false
    @State private var searching = false
    @State private var filling = false           // working out positions the book hasn't reached
    @State private var review: [String]?         // cards left in the review, the current one first
    @State private var reviewTotal = 0
    @State private var reviewRight = 0
    @State private var carrying = false          // past the review move, playing the rest of its line
    @State private var keepLine = false          // the colour is about to change along with the line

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
            controls.padding(.horizontal, 16).padding(.top, 8)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        coach.id("top")
                        if let b = store.book {
                            if !practice { reviewCard { proxy.scrollTo("top") } }
                            if !practice && !b.fixes.filter({ $0.white == white }).isEmpty { fixRail(b) { proxy.scrollTo("top") } }
                            if !practice { list(b) { proxy.scrollTo("top") } }
                        } else { building }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                }
            }
        }
        .background(Theme.bg)
        .onAppear { applyFocus(); sessionReview() }
        .onChange(of: router.startReview) { _, _ in sessionReview() }
        .onDisappear { replyTask?.cancel() }
        .onChange(of: focus.wanted) { _, _ in applyFocus() }
        .task(id: OpeningBook.key(white, pos.epd) + (practice ? "p" : "") + (router.tab == .openings ? "" : "away")) { if router.tab == .openings { await fillBranches() } }
        .onChange(of: white) { _, _ in
            if keepLine { keepLine = false; return }
            practice = false; message = nil; reset()
        }
        .onChange(of: line) { _, _ in showOthers = false }
        .sheet(isPresented: $searching) { OpeningSearchSheet(white: white) { l, w in open(l, w) } }
        .sheet(isPresented: $askClaude) { AskClaudeSheet(position: pos, line: line, opening: name, node: node, playingWhite: white) }
    }

    // MARK: pieces

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Openings").font(Theme.title(26))
                Text(nameLine).font(.app(size: 13, weight: .semibold)).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.75)
            }
            Spacer()
            iconButton("magnifyingglass", "Search openings") { searching = true }.disabled(store.book == nil || review != nil)
            Picker("Color", selection: $white) { Text("White").tag(true); Text("Black").tag(false) }
                .pickerStyle(.segmented).frame(width: 128)
        }
    }

    private var nameLine: String {
        if line.isEmpty { return "\(store.book?.starter == true ? "Popular openings" : "Your repertoire") as \(white ? "White" : "Black")" }
        return name ?? "Move \((line.count + 1) / 2)"
    }

    /// Start · back · next book move · practice · Ask Claude.
    private var controls: some View {
        HStack(spacing: 8) {
            iconButton("backward.end.fill", "Back to the start") { practice = false; message = nil; reset() }.disabled(line.isEmpty || review != nil)
            iconButton("chevron.backward", "Back one move") { back() }.disabled(line.isEmpty || review != nil)
            iconButton("chevron.forward", "Next book move") { forward() }.disabled(nextMove == nil || practice)
            Button {
                if review != nil { endReview(); return }
                replyTask?.cancel(); practice.toggle(); misses = 0; message = nil
                if practice { if line.isEmpty { reset() } else { Task { await autoReplyIfNeeded() } } }
            } label: {
                Label(practice ? "Stop" : "Practice", systemImage: practice ? "stop.fill" : "graduationcap.fill")
                    .font(.app(size: 14, weight: .bold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
                    .background(practice ? Theme.red.opacity(0.8) : Theme.green, in: RoundedRectangle(cornerRadius: 10))
            }
            iconButton("sparkles", "Ask Claude about this position", tint: Theme.amber) { askClaude = true }
        }
    }

    private func iconButton(_ icon: String, _ label: String, tint: Color = .white, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.app(size: 15, weight: .bold)).frame(width: 42, height: 38) }
            .buttonStyle(.plain).foregroundStyle(tint).background(Theme.card2, in: RoundedRectangle(cornerRadius: 10))
            .accessibilityLabel(label)
    }

    /// The one thing to know about this position, in plain words.
    @ViewBuilder private var coach: some View {
        Card {
            if let msg = message {
                Text(msg).font(.app(size: 14, weight: .bold))
                    .foregroundStyle(msg.hasPrefix("✓") ? Theme.green : msg.hasPrefix("✗") ? Theme.red : Theme.muted)
            }
            if store.book == nil {
                Text("Your book is still being built.").font(.app(size: 15)).foregroundStyle(Theme.muted)
            } else if practice, line.count >= OpeningBuilder.mainPly {
                SectionLabel(text: review != nil ? "LINE COMPLETE · \(reviewSpot)" : "LINE COMPLETE")
                Text("\(line.count / 2) moves, all from your book.").font(.app(size: 17, weight: .semibold)).foregroundStyle(.white)
                fullLine
                if review != nil { nextLine(primary: true) }
                else { Button("Practice another") { message = nil; reset() }.buttonStyle(SecondaryStyle(primary: true)) }
            } else if let n = node, n.myTurn, let b = n.bookMove {
                SectionLabel(text: review != nil ? (carrying ? "CARRY ON TO MOVE 15 · " : "REVIEW · ") + reviewSpot : practice ? "YOUR MOVE · FIND THE BOOK MOVE" : "YOUR MOVE")
                if practice {
                    Text(review != nil && !carrying ? "Find your book move for \(white ? "White" : "Black")." : "Play the move on the board.").font(.app(size: 17, weight: .semibold)).foregroundStyle(.white)
                    if carrying { nextLine(primary: false) }
                } else {
                    Text("Play \(b.san)").font(Theme.title(28)).foregroundStyle(Theme.amber)
                    Text(why(b, in: n)).font(.app(size: 14)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                    fullLine
                    if let m = Move(uci: b.uci) { branches(after: [m]) }
                    otherMoves(n)
                }
            } else if let n = node, !n.myTurn, let r = n.likelyReply {
                SectionLabel(text: "\(white ? "BLACK" : "WHITE") TO MOVE")
                Text(practice ? "They're thinking…" : "They usually play \(r.san)").font(.app(size: 17, weight: .semibold)).foregroundStyle(.white)
                if !practice { fullLine; branches(after: []) }
            } else if line.isEmpty {
                SectionLabel(text: "HOW THIS WORKS")
                Text("Pick an opening below, or tap ›. Each time it's your move you'll see the one to play and why. Practice tests you on it.")
                    .font(.app(size: 14)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            } else if filling {
                SectionLabel(text: "GOING DEEPER")
                Text("Working out the next move…").font(.app(size: 15)).foregroundStyle(Theme.muted)
            } else {
                SectionLabel(text: "END OF YOUR BOOK")
                Text(practice ? "Line complete. Well played." : "Past here, play on general principles, or tap ✦ to ask Claude for the plan.")
                    .font(.app(size: 15)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                if review != nil { nextLine(primary: true) }
            }
        }
    }

    /// The line from the first move to move 15: what's been played, then the book moves still to come.
    private var course: (sans: [String], score: Int?) {
        var p = Position.start, sans: [String] = [], score: Int?
        for m in line { sans.append(p.san(m)); p = p.played(m) }
        while sans.count < OpeningBuilder.mainPly, let n = store.book?.node(white, p.epd),
              let c = n.myTurn ? n.bookMove : n.likelyReply, let m = Move(uci: c.uci), p.isLegal(m) {
            if n.myTurn, let e = c.eval { score = e }
            sans.append(p.san(m)); p = p.played(m)
        }
        if score == nil, line.count >= OpeningBuilder.mainPly {   // finished: the last of your moves says how you stand
            var q = Position.start
            for m in line { if let n = store.book?.node(white, q.epd), n.myTurn, let e = n.cands.first(where: { $0.uci == m.uci })?.eval { score = e }; q = q.played(m) }
        }
        return (sans, score)
    }

    @ViewBuilder private var fullLine: some View {
        let c = course
        if c.sans.count > line.count || line.count >= OpeningBuilder.mainPly {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(text: "THE FULL LINE")
                Text(notation(c.sans)).lineSpacing(5).fixedSize(horizontal: false, vertical: true)
                if c.sans.count < OpeningBuilder.mainPly {
                    Text("Working out the rest…").font(.app(size: 12.5)).foregroundStyle(Theme.dim)
                } else if let s = c.score {
                    Text(standing(s)).font(.app(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                }
            }
            .padding(.top, 6)
        }
    }

    /// Played moves dim, your coming moves amber, theirs white.
    private func notation(_ sans: [String]) -> AttributedString {
        var out = AttributedString()
        for (i, san) in sans.enumerated() {
            if i % 2 == 0 {
                var n = AttributedString("\(i / 2 + 1).\u{00A0}"); n.foregroundColor = Theme.dim; n.font = .system(size: AppFont.scaled(13, type)); out += n
            }
            var m = AttributedString(san.replacingOccurrences(of: "-", with: "\u{2011}") + (i % 2 == 0 ? "\u{00A0}" : "  "))
            m.foregroundColor = i < line.count ? Theme.dim : (i % 2 == 0) == white ? Theme.amber : .white
            m.font = .system(size: AppFont.scaled(14.5, type), weight: (i % 2 == 0) == white ? .bold : .regular)
            out += m
        }
        return out
    }

    private func standing(_ cp: Int) -> String {
        let pawns = String(format: "%.1f", Double(abs(cp)) / 100)
        if abs(cp) >= 900 { return cp > 0 ? "By move 15 you're winning." : "By move 15 you're losing." }
        if abs(cp) < 30 { return "By move 15 the game is about level." }
        return cp > 0 ? "By move 15 you're about \(pawns) pawns better." : "By move 15 you're about \(pawns) pawns worse."
    }

    /// "If they play this, you play that": their common replies after `moves`, with your answer to each.
    private struct Branch: Identifiable { var id: String { reply.uci }; let reply: OpeningBook.Cand; let how: String; let answer: OpeningBook.Cand? }

    private func replies(_ n: OpeningBook.Node) -> [OpeningBook.Cand] {
        let met = n.cands.reduce(0) { $0 + $1.mine }
        return Array(n.cands.filter { Double($0.mine) / Double(max(met, 1)) >= 0.03 || ($0.masters ?? 0) >= 8 || ($0.masters == nil && $0.mine == 0) }
            .sorted { ($0.mine, $0.masters ?? 0, $0.eval ?? -99999) > ($1.mine, $1.masters ?? 0, $1.eval ?? -99999) }.prefix(4))
    }

    @ViewBuilder private func branches(after moves: [Move]) -> some View {
        let p = moves.reduce(pos) { $0.played($1) }
        if let n = store.book?.node(white, p.epd), !n.myTurn {
            let met = n.cands.reduce(0) { $0 + $1.mine }
            let rows = replies(n).map { c in
                Branch(reply: c, how: c.mine > 0 ? (met >= 5 ? "\(Int((Double(c.mine) / Double(met) * 100).rounded()))% of your games" : "met \(c.mine)×")
                       : c.masters.map { "\(Int($0.rounded()))% of masters" } ?? "Stockfish",
                       answer: Move(uci: c.uci).flatMap { store.book?.node(white, p.played($0).epd)?.bookMove })
            }
            if !rows.isEmpty {
                VStack(spacing: 0) {
                    HStack {
                        Text("IF THEY PLAY").frame(maxWidth: .infinity, alignment: .leading)
                        Text("YOU PLAY")
                        Color.clear.frame(width: 12, height: 1)
                    }
                    .font(.app(size: 10, weight: .heavy)).tracking(0.8).foregroundStyle(Theme.dim).padding(.bottom, 4)
                    ForEach(rows) { r in
                        Divider().overlay(Theme.line)
                        Button {
                            guard let m = Move(uci: r.reply.uci) else { return }
                            replyTask?.cancel(); message = nil; line += moves + [m]
                        } label: {
                            HStack(spacing: 8) {
                                Text(r.reply.san).font(.app(size: 16, weight: .bold)).foregroundStyle(.white).frame(width: 58, alignment: .leading)
                                Text(r.how).font(.app(size: 12.5)).foregroundStyle(Theme.muted)
                                Spacer()
                                Text(r.answer?.san ?? "…").font(.app(size: 16, weight: .bold)).foregroundStyle(Theme.amber)
                                Image(systemName: "chevron.right").font(.app(size: 11, weight: .bold)).foregroundStyle(Theme.dim).frame(width: 12)
                            }
                            .padding(.vertical, 9).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("If they play \(r.reply.san), you play \(r.answer?.san ?? "not worked out yet"). \(r.how).")
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    /// Fills in what the branch table needs here: this position, the one after your move, and your answer to each reply.
    private func fillBranches() async {
        guard store.book != nil, line.count < (practice ? OpeningBuilder.mainPly : 40) else { return }
        try? await Task.sleep(for: .milliseconds(practice ? 50 : 500))   // not while moves are being played out
        guard !Task.isCancelled else { return }
        let start = pos, w = white
        var moves = line.map(\.uci), added = false
        filling = true
        defer { filling = false; if added { store.save() } }
        func fill(_ p: Position, _ l: [String]) async { if await store.fillBook(w, p, line: l) { added = true } }
        let stuck = nextMove == nil
        await fill(start, moves)
        guard !Task.isCancelled else { return }
        if practice, stuck, start.whiteToMove != w { await autoReplyIfNeeded(); return }   // your next move is worked out once they've replied
        var p = start
        if start.whiteToMove == w {
            guard let b = store.book?.node(w, start.epd)?.bookMove, let m = Move(uci: b.uci) else { return }
            p = start.played(m); moves.append(b.uci)
            await fill(p, moves)
        }
        guard !Task.isCancelled, let n = store.book?.node(w, p.epd) else { return }
        for c in replies(n) {
            guard !Task.isCancelled, let m = Move(uci: c.uci) else { return }
            await fill(p.played(m), moves + [c.uci])
        }
        if practice { return }
        if start.whiteToMove != w { await autoReplyIfNeeded() }   // the reply wasn't known when you moved
        // Then carry the line on to move 15, one move at a time.
        p = start; moves = line.map(\.uci)
        while moves.count < OpeningBuilder.mainPly, !Task.isCancelled {
            await fill(p, moves)
            guard !Task.isCancelled, let n = store.book?.node(w, p.epd), let c = n.myTurn ? n.bookMove : n.likelyReply,
                  let m = Move(uci: c.uci), p.isLegal(m) else { return }
            p = p.played(m); moves.append(c.uci)
        }
    }

    // MARK: review

    @ViewBuilder private func reviewCard(_ toTop: @escaping () -> Void) -> some View {
        let due = store.dueOpenings
        if !due.isEmpty {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(due.count) line\(due.count == 1 ? "" : "s") to review").font(.app(size: 15, weight: .semibold)).foregroundStyle(.white)
                    Text("Find the move you missed, then play on to move 15").font(.app(size: 12.5)).foregroundStyle(Theme.muted)
                }
                Spacer()
                Button {
                    toTop(); startReview(5)
                } label: {
                    Text("Review").font(.app(size: 15, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.vertical, 10).background(Theme.green, in: RoundedRectangle(cornerRadius: 10))
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private var reviewSpot: String { "\(reviewTotal - (review?.count ?? 0) + 1) OF \(reviewTotal)" }

    private func startReview(_ n: Int) {
        let due = store.dueOpenings.prefix(n).map(\.id)
        guard !due.isEmpty else { return }
        review = due; reviewTotal = due.count; reviewRight = 0; message = nil; showCard()
    }
    /// Starts by itself when today's session gets to the openings.
    private func sessionReview() {
        guard router.startReview else { return }
        router.startReview = false
        startReview(SessionFlow.openings)
        if review == nil { flow.finished(.openings) }
    }
    private func nextLine(primary: Bool) -> some View {
        Button((review?.count ?? 0) > 1 ? "Next line" : "Finish review") { review?.removeFirst(); message = nil; showCard() }
            .buttonStyle(SecondaryStyle(primary: primary))
    }

    /// Puts the next card's position on the board, or finishes.
    private func showCard() {
        replyTask?.cancel(); carrying = false
        while let id = review?.first {
            if let c = store.cards[id], let n = store.openingNode(c) {
                if white != n.white { keepLine = true; white = n.white }
                practice = true; misses = 0
                line = (n.line ?? []).compactMap { Move(uci: $0) }
                return
            }
            review?.removeFirst()
        }
        let right = reviewRight, total = reviewTotal
        endReview(); message = "✓ Review done: \(right) of \(total) first try"
        store.markTrained(); flow.finished(.openings)
    }

    private func endReview() { review = nil; carrying = false; practice = false; message = nil; misses = 0; reset() }

    private func why(_ b: OpeningBook.Cand, in n: OpeningBook.Node) -> String {
        let habit = n.cands.max { $0.mine < $1.mine }
        var parts: [String] = []
        if let h = habit, h.mine >= 2, h.uci != b.uci {
            let cost = (b.eval ?? 0) - (h.eval ?? b.eval ?? 0)
            parts.append("You usually play \(h.san) (\(h.mine) games, \(Int((h.myScore ?? 0).rounded()))%)" + (cost >= 25 ? ", which gives away about \(String(format: "%.1f", Double(cost) / 100)) pawns." : "."))
        } else if b.mine >= 2 {
            parts.append("Your usual move: \(b.mine) games, you score \(Int((b.myScore ?? 0).rounded()))%.")
        }
        if let m = b.masters { parts.append("Masters play it \(Int(m.rounded()))% of the time\(n.fromMasters && store.book?.starter != true ? " (past your own games)" : "").") }
        else { parts.append(n.engine == true ? "Past the master games: Stockfish's choice." : "Stockfish's choice here.") }
        return parts.joined(separator: " ")
    }

    @State private var showOthers = false
    @State private var showAll = false
    @ViewBuilder private func otherMoves(_ n: OpeningBook.Node) -> some View {
        let others = n.cands.filter { !$0.book && ($0.mine > 0 || ($0.masters ?? 0) >= 5) }.prefix(4)
        if !others.isEmpty {
            Button { withAnimation(.snappy) { showOthers.toggle() } } label: {
                Label(showOthers ? "Hide other moves" : "Other moves", systemImage: showOthers ? "chevron.up" : "chevron.down")
                    .font(.app(size: 13, weight: .semibold)).foregroundStyle(Theme.dim)
            }
            .buttonStyle(.plain)
            if showOthers {
                ForEach(Array(others), id: \.uci) { c in
                    Button { if let m = Move(uci: c.uci) { userMove(m) } } label: {
                        HStack {
                            Text(c.san).font(.app(size: 15, weight: .bold)).foregroundStyle(.white).frame(width: 60, alignment: .leading)
                            Text([c.masters.map { "masters \(Int($0.rounded()))%" }, c.mine > 0 ? "you \(c.mine)× · \(Int((c.myScore ?? 0).rounded()))%" : nil]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(.app(size: 12.5)).foregroundStyle(Theme.muted)
                            Spacer()
                        }
                        .padding(.vertical, 3).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func fixRail(_ b: OpeningBook, _ toTop: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            SectionLabel(text: "MOVES TO FIX")
            Text("Spots where your usual move loses ground. Tap one to see it.").font(.app(size: 12.5)).foregroundStyle(Theme.dim)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(b.fixes.filter { $0.white == white }) { f in
                        Button { practice = false; message = nil; setLine(f.line.compactMap { Move(uci: $0) }); toTop() } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(f.name.map(OpeningNames.family) ?? "Your line").font(.app(size: 12, weight: .heavy)).foregroundStyle(Theme.amber).lineLimit(1)
                                Text("Play \(f.book), not \(f.played)").font(.app(size: 15, weight: .bold)).foregroundStyle(.white)
                                Text("Came up in \(f.games) games").font(.app(size: 11.5)).foregroundStyle(Theme.dim)
                            }
                            .frame(width: 190, alignment: .leading).padding(12)
                            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.amber.opacity(0.35)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    private func list(_ b: OpeningBook, _ toTop: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            let favs = store.favorites(white: white)
            if b.starter == true { ownBookComing.padding(.bottom, 8) }
            if !favs.isEmpty {
                SectionLabel(text: "FAVORITES")
                VStack(spacing: 0) {
                    ForEach(Array(favs.enumerated()), id: \.element) { i, f in
                        if i > 0 { Divider().overlay(Theme.line) }
                        let o = b.openings.first { $0.white == white && $0.name == f }
                        row(f, o, o?.line ?? OpeningCatalog.line(f), toTop)
                    }
                }
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 14)).padding(.bottom, 8)
            }
            SectionLabel(text: "\(b.starter == true ? "POPULAR" : "YOUR") OPENINGS AS \(white ? "WHITE" : "BLACK")")
            VStack(spacing: 0) {
                let all = b.openings.filter { $0.white == white }
                let os = showAll ? all : Array(all.prefix(8))
                if os.isEmpty { Text("Not enough games yet.").font(.app(size: 14)).foregroundStyle(Theme.dim).padding(14) }
                ForEach(Array(os.enumerated()), id: \.element.id) { i, o in
                    if i > 0 { Divider().overlay(Theme.line) }
                    row(o.name, o, o.line, toTop)
                }
            }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            let hidden = b.openings.filter { $0.white == white }.count - 8
            if hidden > 0 {
                Button(showAll ? "Show fewer" : "Show all (\(hidden) more)") { withAnimation(.snappy) { showAll.toggle() } }
                    .font(.app(size: 13.5, weight: .semibold)).foregroundStyle(Theme.amber)
            }
            Text("The book move is the best-scoring move masters play (Lichess masters database), checked by Stockfish; where master games run out, it's Stockfish's own line.\(b.starter == true ? "" : " Your own move is kept when it's sound. Built \(b.built.formatted(.relative(presentation: .named))).")")
                .font(.app(size: 11.5)).foregroundStyle(Theme.dim)
            if store.deepening, let p = store.bookProgress {
                HStack(spacing: 8) {
                    ProgressView(value: p).tint(Theme.green).frame(width: 80)
                    Text("Adding deeper lines…").font(.app(size: 11.5)).foregroundStyle(Theme.dim)
                }
            }
            if b.starter != true { Button("Rebuild book") { Task { await store.buildBook() } }.font(.app(size: 13, weight: .semibold)).disabled(store.bookProgress != nil) }
        }
    }

    private func row(_ name: String, _ o: OpeningBook.Opening?, _ line: [String], _ toTop: @escaping () -> Void) -> some View {
        HStack(spacing: 0) {
            Button { toTop(); open(line, white) } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.app(size: 15, weight: .semibold)).foregroundStyle(.white).multilineTextAlignment(.leading)
                        Text(o.flatMap { $0.games > 0 ? "\($0.won)–\($0.lost)–\($0.drawn) in \($0.games) games" : nil } ?? (store.book?.starter == true ? "To move 15" : "Not in your games yet")).font(.app(size: 12.5)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    if let o, o.games > 0 {
                        Text("\(Int(o.score.rounded()))%").font(.app(size: 15, weight: .bold).monospacedDigit())
                            .foregroundStyle(o.score >= 50 ? Theme.green : o.score < 40 ? Theme.red : Theme.amber)
                    }
                }
                .padding(.leading, 14).padding(.vertical, 11).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            StarButton(name: name, white: white).padding(.horizontal, 4)
        }
    }

    /// Plays an opening onto the board, from the list or from search.
    private func open(_ l: [String], _ w: Bool) {
        practice = false; message = nil
        if white != w { keepLine = true; white = w }
        play(l.compactMap { Move(uci: $0) })
    }

    private var nextMove: Move? {
        guard let n = node, let c = n.myTurn ? n.bookMove : n.likelyReply else { return nil }
        return Move(uci: c.uci)
    }

    private func forward() {
        replyTask?.cancel(); message = nil
        guard let m = nextMove, pos.isLegal(m) else { return }
        line.append(m)
    }

    @ViewBuilder private var building: some View {
        Card {
            Text("Building your book").font(Theme.title(22))
            Text("Check Engine walks your games, then follows each opening to move 15 with master games and Stockfish. It starts once your recent games are reviewed.")
                .font(.app(size: 14)).foregroundStyle(Theme.muted)
            if let p = store.bookProgress { ProgressView(value: p).tint(Theme.green) }
            else if let a = store.analysing { AnalysisProgress(done: a.done, total: a.total, current: a.current) }
        }
    }

    /// Shown with the starter book, until the player's own is ready.
    private var ownBookComing: some View {
        Card {
            Text("Your own book is on its way").font(.app(size: 15, weight: .semibold)).foregroundStyle(.white)
            Text(store.games.isEmpty ? "Play some games on Chess.com and it will be built from the openings you use. Until then, start with these."
                 : "It's built from your games once the recent ones are reviewed. Until then, start with these.")
                .font(.app(size: 13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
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

    /// Shows an opening move by move. Anything else you do on the board stops it.
    private func play(_ moves: [Move]) {
        replyTask?.cancel(); line = []
        replyTask = Task {
            for m in moves {
                try? await Task.sleep(for: .milliseconds(220))
                guard !Task.isCancelled, pos.isLegal(m) else { return }
                line.append(m)
            }
        }
    }

    private func applyFocus() {
        guard let f = focus.wanted, store.book != nil else { return }
        focus.wanted = nil
        if review != nil { endReview() }
        if white != f.white { keepLine = true; white = f.white }
        setLine(f.line.compactMap { Move(uci: $0) }); practice = true; message = nil; misses = 0
    }

    private func userMove(_ m: Move) {
        let here = pos
        if review != nil && here.whiteToMove != white { return }   // the next card is on its way
        guard here.isLegal(m) || here.isLegal(Move(from: m.from, to: m.to, promo: .queen)) else { return }
        let mv = here.isLegal(m) ? m : Move(from: m.from, to: m.to, promo: .queen)
        if practice, here.whiteToMove == white, let n = node, let b = n.bookMove {
            if mv.uci != b.uci {
                if let e = n.cands.first(where: { $0.uci == mv.uci })?.eval, let best = b.eval, best - e < 35 {   // about as good: no harm done
                    message = "\(here.san(mv)) is good too, but your book has another move. Try again."
                    return
                }
                misses += 1
                if misses == 1 { store.practised(n, found: false) }
                message = misses >= 2 ? "✗ Not the book move. Hint: it's \(here[Move(uci: b.uci)!.from].map { String(describing: $0.kind) } ?? "a piece") from \(Move(uci: b.uci)!.from.name)." : "✗ Not the book move. Try again."
                return   // the board slides the piece back
            }
            if misses == 0 { store.practised(n, found: true); if !carrying { reviewRight += 1 } }
            message = "✓ \(b.san) is right" + (review != nil && misses > 0 ? ". It'll come back tomorrow" : ""); misses = 0
            if review != nil { carrying = true }
        } else if practice, node == nil || node?.bookMove == nil {
            message = nil
        }
        replyTask?.cancel()
        line.append(mv)
        Task { await autoReplyIfNeeded() }
    }

    private func autoReplyIfNeeded() async {
        guard autoReply || review != nil, pos.whiteToMove != white, !(practice && line.count >= OpeningBuilder.mainPly) else { return }
        let k = line.count
        replyTask?.cancel()
        replyTask = Task {
            try? await Task.sleep(for: .milliseconds(650))
            guard !Task.isCancelled, line.count == k, let n = node, let c = practice && review == nil ? mixedReply(n) : n.likelyReply, let m = Move(uci: c.uci), pos.isLegal(m) else { return }
            line.append(m)
        }
    }

    /// In practice the opponent varies, by how often you face each reply, among the ones the book answers.
    private func mixedReply(_ n: OpeningBook.Node) -> OpeningBook.Cand? {
        let known = replies(n).filter { c in Move(uci: c.uci).flatMap { store.book?.node(white, pos.played($0).epd)?.bookMove } != nil }
        let met = known.reduce(0) { $0 + $1.mine } > 0
        let weights = known.map { met ? Double($0.mine) : max($0.masters ?? 0, 1) }
        var x = Double.random(in: 0..<max(weights.reduce(0, +), 0.001))
        for (c, w) in zip(known, weights) { x -= w; if x < 0 { return c } }
        return n.likelyReply
    }
}


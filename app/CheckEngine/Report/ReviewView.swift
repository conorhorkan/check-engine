import SwiftUI

/// Every move of a game: board, eval bar from your side, the move list with marks.
struct ReviewView: View {
    let id: String
    let startPly: Int
    @EnvironmentObject private var store: AppStore
    @State private var ply = 0          // number of moves played on the board
    @State private var showBest = true

    var body: some View {
        if let r = store.reports[id] {
            let pos = r.position(before: ply)
            let last = ply > 0 ? r.moves[ply - 1] : nil
            let evalW = ply > 0 ? r.moves[ply - 1].after : (r.moves.first?.before ?? 0)
            VStack(spacing: 10) {
                ScreenHeader(label: "REVIEW · \(r.moves.count) MOVES", title: r.title).padding(.horizontal, 16)
                HStack(spacing: 6) {
                    EvalBar(cp: r.playedWhite ? evalW : -evalW)
                    BoardView(position: pos, lastMove: last.flatMap { Move(uci: $0.uci) }, flipped: !r.playedWhite,
                              arrows: arrows(last))
                }
                .padding(.horizontal, 10)
                moveInfo(r, last: last, ply: ply)
                    .padding(.horizontal, 16)
                moveList(r)
                controls(r, pos)
                    .padding(.horizontal, 16).padding(.bottom, 8)
            }
            .background(Theme.bg)
            .toolbar(.hidden, for: .navigationBar)
            .onAppear { ply = min(startPly + 1, r.moves.count) }   // startPly is the move to show: open just after it
        }
    }

    /// The engine's choice for the move just played, when you played something else.
    private func arrows(_ m: MoveReview?) -> [BoardArrow] {
        guard showBest, let m, m.mine, m.uci != m.best, m.category != .book, let b = Move(uci: m.best) else { return [] }
        return [BoardArrow(from: b.from, to: b.to)]
    }

    private func moveInfo(_ r: GameReport, last: MoveReview?, ply: Int) -> some View {
        HStack(spacing: 10) {
            if let m = last {
                CategoryBadge(category: m.category)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(r.moveNumber(ply - 1)) \(m.san) · \(m.category.label)").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                    Text(m.uci == m.best || m.category == .book ? (m.mine ? "Engine agrees." : "Their move.")
                         : "Best was \(m.bestSan). Eval \(evalText(r.playedWhite ? m.after : -m.after)) for you.")
                        .font(.system(size: 13)).foregroundStyle(Theme.muted)
                }
            } else {
                Text("Start position. Tap › to step through, or tap any move.").font(.system(size: 14)).foregroundStyle(Theme.muted)
            }
            Spacer()
        }
        .frame(minHeight: 44)
    }

    private func moveList(_ r: GameReport) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: [GridItem(.fixed(34)), GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 4) {
                    let whiteFirst = Position(fen: r.startFEN)?.whiteToMove ?? true
                    let offset = whiteFirst ? 0 : 1
                    ForEach(0..<((r.moves.count + offset + 1) / 2), id: \.self) { row in
                        Text("\(row + 1).").font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.dim)
                        cell(r, row * 2 - offset)
                        cell(r, row * 2 + 1 - offset)
                    }
                }
                .padding(.horizontal, 16)
            }
            .onChange(of: ply) { _, p in withAnimation { proxy.scrollTo(max(0, p - 1), anchor: .center) } }
        }
        .frame(maxHeight: .infinity)
    }

    @ViewBuilder private func cell(_ r: GameReport, _ i: Int) -> some View {
        if i >= 0 && i < r.moves.count {
            let m = r.moves[i]
            Button { ply = i + 1 } label: {
                HStack(spacing: 4) {
                    Text(m.san + m.category.mark).font(.system(size: 14, weight: m.mine ? .semibold : .regular))
                        .foregroundStyle(m.mine && !m.category.mark.isEmpty ? m.category.color : (m.mine ? .white : Theme.muted))
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6).padding(.vertical, 4)
                .background(ply == i + 1 ? Theme.card2 : .clear, in: RoundedRectangle(cornerRadius: 6))
            }
            .id(i)
        } else { Color.clear.frame(height: 1) }
    }

    private func controls(_ r: GameReport, _ pos: Position) -> some View {
        HStack(spacing: 8) {
            Button { ply = max(0, ply - 1) } label: { Image(systemName: "chevron.left").frame(maxWidth: .infinity) }
                .buttonStyle(SecondaryStyle()).accessibilityLabel("Previous move")
            Button { ply = min(r.moves.count, ply + 1) } label: { Image(systemName: "chevron.right").frame(maxWidth: .infinity) }
                .buttonStyle(SecondaryStyle()).accessibilityLabel("Next move")
            if pos.legalMoves().isEmpty == false {
                NavigationLink(value: Route.playOut(fen: pos.fen, elo: r.oppRating, white: r.playedWhite, title: "From move \(ply / 2 + 1) vs \(String(r.oppRating))")) {
                    Text("Play it out")
                }
                .buttonStyle(SecondaryStyle(primary: true))
                .frame(maxWidth: 140)
            }
        }
    }
}

struct EvalBar: View {
    let cp: Int   // from the viewer's side
    var body: some View {
        GeometryReader { g in
            let w = WinChance.of(cp) / 100
            VStack(spacing: 0) {
                Rectangle().fill(Color(hex: 0x403d39)).frame(height: g.size.height * (1 - w))
                Rectangle().fill(Color(hex: 0xf0efea))
            }
            .animation(.easeOut(duration: 0.3), value: cp)
        }
        .frame(width: 12)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .accessibilityLabel("Evaluation \(evalText(cp)) for you")
    }
}

import SwiftUI

struct BoardArrow: Hashable {
    let from: Square
    let to: Square
    var color: Color = Theme.green.opacity(0.85)
}

/// The chessboard. Pieces can be dragged (they lift under the finger and slide back
/// from an illegal square) or moved tap-tap. Moves played from outside slide into place.
struct BoardView: View {
    let position: Position
    var lastMove: Move? = nil
    var flipped = false
    var movable = false
    var arrows: [BoardArrow] = []
    var marks: [Square: Color] = [:]
    var onMove: (Move) -> Void = { _ in }

    @AppStorage("boardTheme") private var theme = "green"
    @AppStorage("coordinates") private var coordinates = true

    struct Sprite: Identifiable { let id: Int; var piece: Piece; var square: Square }
    @State private var sprites: [Sprite] = []
    @State private var shown: Position?
    @State private var nextID = 0
    @State private var selected: Square?
    @State private var press: Square?
    @State private var dragID: Int?
    @State private var dragPoint: CGPoint = .zero

    private var light: Color { theme == "wood" ? Color(hex: 0xe9d2a8) : Color(hex: 0xebecd0) }
    private var dark: Color { theme == "wood" ? Color(hex: 0xb07f55) : Color(hex: 0x739552) }

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height), sq = side / 8
            ZStack(alignment: .topLeading) {
                squares(sq)
                ForEach(sprites) { s in
                    let lifted = s.id == dragID
                    Image(s.piece.asset).resizable().interpolation(.high)
                        .frame(width: sq, height: sq)
                        .scaleEffect(lifted ? 1.18 : 1)
                        .shadow(color: .black.opacity(lifted ? 0.35 : 0), radius: 6, y: 4)
                        .position(lifted ? dragPoint : center(s.square, sq))
                        .zIndex(lifted ? 10 : 1)
                        .animation(lifted ? nil : .easeOut(duration: 0.18), value: s.square)
                }
                arrowLayer(sq).allowsHitTesting(false).zIndex(20)
            }
            .frame(width: side, height: side)
            .contentShape(Rectangle())
            .gesture(drag(sq), including: movable ? .all : .subviews)
        }
        .aspectRatio(1, contentMode: .fit)
        .onAppear { sync(to: position, animated: false) }
        .onChange(of: position) { _, new in sync(to: new, animated: true); selected = nil }
        .accessibilityElement()
        .accessibilityLabel("Chessboard")
        .accessibilityValue(describe())
    }

    // MARK: drawing

    private func center(_ s: Square, _ sq: CGFloat) -> CGPoint {
        let col = flipped ? 7 - s.file : s.file, row = flipped ? s.rank : 7 - s.rank
        return CGPoint(x: (CGFloat(col) + 0.5) * sq, y: (CGFloat(row) + 0.5) * sq)
    }
    private func square(at p: CGPoint, _ sq: CGFloat) -> Square? {
        let col = Int(floor(p.x / sq)), row = Int(floor(p.y / sq))
        guard (0..<8).contains(col), (0..<8).contains(row) else { return nil }
        return (flipped ? row : 7 - row) * 8 + (flipped ? 7 - col : col)
    }

    private func squares(_ sq: CGFloat) -> some View {
        let targets = selected.map { s in movable ? position.legalMoves(from: s).map(\.to) : [] } ?? []
        return ZStack(alignment: .topLeading) {
            ForEach(0..<64, id: \.self) { s in
                let isLight = (s.file + s.rank) % 2 == 1
                let tint: Color? = marks[s] ?? (s == selected || s == lastMove?.from || s == lastMove?.to ? Color(hex: 0xf5f682).opacity(0.5) : nil)
                Rectangle().fill(isLight ? light : dark)
                    .overlay(tint.map { Rectangle().fill($0) })
                    .overlay(alignment: .topLeading) {
                        if coordinates && s.file == (flipped ? 7 : 0) {
                            Text(String(s.rank + 1)).font(.system(size: sq * 0.2, weight: .bold)).foregroundStyle(isLight ? dark : light).padding(2)
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if coordinates && s.rank == (flipped ? 7 : 0) {
                            Text(String(s.name.first!)).font(.system(size: sq * 0.2, weight: .bold)).foregroundStyle(isLight ? dark : light).padding(2)
                        }
                    }
                    .overlay {
                        if targets.contains(s) {
                            if position[s] != nil { Circle().stroke(.black.opacity(0.18), lineWidth: sq * 0.09).padding(sq * 0.05) }
                            else { Circle().fill(.black.opacity(0.18)).frame(width: sq * 0.3) }
                        }
                    }
                    .frame(width: sq, height: sq)
                    .position(center(s, sq))
            }
        }
    }

    private func arrowLayer(_ sq: CGFloat) -> some View {
        Canvas { ctx, _ in
            for a in arrows {
                let p0 = center(a.from, sq), p1 = center(a.to, sq)
                let dx = p1.x - p0.x, dy = p1.y - p0.y, len = max(1, hypot(dx, dy))
                let ux = dx / len, uy = dy / len, head = sq * 0.42, w = sq * 0.17
                let tip = CGPoint(x: p1.x - ux * sq * 0.12, y: p1.y - uy * sq * 0.12)
                let base = CGPoint(x: tip.x - ux * head, y: tip.y - uy * head)
                var line = Path(); line.move(to: CGPoint(x: p0.x + ux * sq * 0.2, y: p0.y + uy * sq * 0.2)); line.addLine(to: base)
                ctx.stroke(line, with: .color(a.color), style: StrokeStyle(lineWidth: w, lineCap: .butt))
                var tri = Path()
                tri.move(to: tip)
                tri.addLine(to: CGPoint(x: base.x - uy * head * 0.55, y: base.y + ux * head * 0.55))
                tri.addLine(to: CGPoint(x: base.x + uy * head * 0.55, y: base.y - ux * head * 0.55))
                tri.closeSubpath()
                ctx.fill(tri, with: .color(a.color))
            }
        }
    }

    // MARK: input

    private func drag(_ sq: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if press == nil { press = square(at: v.startLocation, sq) }
                let moved = hypot(v.translation.width, v.translation.height) > 8
                if moved, dragID == nil, movable, let p = press, let pc = position[p], pc.white == position.whiteToMove {
                    dragID = sprites.first { $0.square == p }?.id
                    selected = p
                }
                if dragID != nil { dragPoint = v.location }
            }
            .onEnded { v in
                defer { press = nil; dragID = nil }
                guard movable, let p = press else { return }
                if dragID != nil {
                    if let t = square(at: v.location, sq), t != p, tryMove(p, t) { return }
                    selected = nil   // slides back
                    return
                }
                if let s = selected, s != p, tryMove(s, p) { return }
                if let pc = position[p], pc.white == position.whiteToMove { selected = selected == p ? nil : p } else { selected = nil }
            }
    }

    private func tryMove(_ from: Square, _ to: Square) -> Bool {
        var m = Move(from: from, to: to)
        if position[from]?.kind == .pawn, to.rank == 0 || to.rank == 7 { m.promo = .queen }
        guard position.isLegal(m) else { return false }
        // Put the dragged piece straight onto its square so it doesn't fly back first.
        if let i = sprites.firstIndex(where: { $0.square == from }) { sprites[i].square = to }
        selected = nil
        let before = position
        onMove(m)
        // If the owner didn't accept the move (a wrong puzzle answer), slide the piece back.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            if shown == before { sync(to: before, animated: true) }
        }
        return true
    }

    // MARK: keeping sprites in step with the position

    private func sync(to new: Position, animated: Bool) {
        var keep: [Sprite] = []
        var gone: [Sprite] = []
        for s in sprites { if new[s.square] == s.piece { keep.append(s) } else { gone.append(s) } }
        var arriving: [(Square, Piece)] = []
        for s in 0..<64 { if let pc = new[s], !keep.contains(where: { $0.square == s }) { arriving.append((s, pc)) } }
        var result = keep
        for (s, pc) in arriving {
            // Reuse a sprite of the same piece (a move), else a same-colour pawn (a promotion).
            let pick = gone.enumerated().filter { $0.element.piece == pc }.min { abs($0.element.square - s) < abs($1.element.square - s) }
                ?? gone.enumerated().first { $0.element.piece == Piece(.pawn, white: pc.white) && $0.element.square.file == s.file }
            if let (i, old) = pick {
                gone.remove(at: i)
                result.append(Sprite(id: old.id, piece: pc, square: s))
            } else {
                result.append(Sprite(id: nextID, piece: pc, square: s)); nextID += 1
            }
        }
        if animated { withAnimation(.easeOut(duration: 0.18)) { sprites = result } } else { sprites = result }
        shown = new
    }

    private func describe() -> String {
        let pieces = (0..<64).compactMap { s in position[s].map { "\($0.white ? "white" : "black") \($0.kind) \(s.name)" } }
        return (position.whiteToMove ? "White to move. " : "Black to move. ") + pieces.joined(separator: ", ")
    }
}

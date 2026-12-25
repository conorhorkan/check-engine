import SwiftUI

/// One split-flap tile. When `target` changes it flips through random digits and lands on it.
struct FlapCell: View {
    let target: Character
    var delay: Double = 0
    var size: CGFloat = 28

    @State private var shown: Character = " "
    @State private var tilt = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(String(shown))
            .font(.system(size: size, weight: .bold).monospacedDigit())
            .foregroundStyle(.white)
            .frame(width: size * 1.22, height: size * 1.64)
            .background(Theme.flapCell, in: RoundedRectangle(cornerRadius: 6))
            .overlay(Rectangle().fill(.black.opacity(0.7)).frame(height: 1))
            .rotation3DEffect(.degrees(tilt), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
            .task(id: target) { await flip() }
            .accessibilityHidden(true)
    }

    private func flip() async {
        if target == " " || reduceMotion { shown = target; return }
        try? await Task.sleep(for: .seconds(delay))
        let turns = Int.random(in: 6...12)
        for k in 0...turns {
            if Task.isCancelled { return }
            withAnimation(.linear(duration: 0.03)) { tilt = -60 }
            try? await Task.sleep(for: .milliseconds(30))
            if Task.isCancelled { tilt = 0; return }   // a newer value has taken over: don't write over it
            shown = k == turns ? target : (target.isNumber ? Character(String(Int.random(in: 0...9))) : target)
            withAnimation(.linear(duration: 0.03)) { tilt = 0 }
            try? await Task.sleep(for: .milliseconds(38))
        }
    }
}

/// Flaps for any short text, e.g. 47% or 3/10.
struct Flaps: View {
    let text: String
    var size: CGFloat = 28
    var body: some View {
        let chars = Array(text)
        HStack(spacing: size * 0.13) {
            ForEach(chars.indices, id: \.self) { i in FlapCell(target: chars[i], delay: Double(i) * 0.08, size: size) }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore).accessibilityLabel(text)
    }
}

/// A labelled row of four flaps, e.g. WON  · · 2 3
struct FlapRow: View {
    let label: String
    let value: String
    var delay: Double = 0
    var highlight = false

    var body: some View {
        let chars = Array(String(repeating: " ", count: max(0, 4 - value.count)) + value)
        HStack {
            Text(label).font(.app(size: 12, weight: .heavy)).tracking(1)
                .foregroundStyle(highlight ? Theme.winInk : Theme.muted)
            Spacer()
            HStack(spacing: 4) {
                ForEach(chars.indices, id: \.self) { i in
                    FlapCell(target: chars[i], delay: delay + Double(i) * 0.09)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(highlight ? Theme.winBg : Theme.card, in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label.capitalized): \(value.trimmingCharacters(in: .whitespaces))")
    }
}

/// A small labelled flap counter, e.g. STREAK 0 4 (used on Puzzles, Reports, Stats).
struct FlapStat: View {
    let label: String
    let value: String
    var width = 3
    var size: CGFloat = 20
    var delay: Double = 0
    var body: some View {
        let chars = Array(String(repeating: " ", count: max(0, width - value.count)) + value.suffix(width))
        VStack(spacing: 6) {
            HStack(spacing: 3) {
                ForEach(chars.indices, id: \.self) { i in FlapCell(target: chars[i], delay: delay + Double(i) * 0.08, size: size) }
            }
            Text(label).font(.app(size: 10, weight: .heavy)).tracking(1).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label.capitalized): \(value)")
    }
}

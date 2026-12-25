import SwiftUI

/// The four ways to train besides puzzles, with where you are in each.
struct TrainView: View {
    @EnvironmentObject private var store: AppStore

    /// The one that works on your focus, or on your biggest leak when there's no focus.
    static func suggested(_ h: Habit?) -> Route? {
        switch h?.drills.first(where: { $0 != .puzzles }) {
        case .closer: .closer
        case .critical: .critical
        case .threats: .threats
        default: nil
        }
    }

    var body: some View {
        let focus = store.loop.focus.flatMap { $0.isUp() ? nil : $0.habit }
        let pick = Self.suggested(focus ?? store.leaks?.order.first)
        let c = store.closer
        VStack(spacing: 0) {
            ScreenHeader(label: "FROM YOUR GAMES", title: "Train").padding(.horizontal, 16)
            ScrollView {
                VStack(spacing: 10) {
                    card(.closer, "Closer", "Win the games you let slip, against tougher and tougher opponents.", "WON", "\(min(Closer.rungs, c.rung - 1))/\(Closer.rungs)", pick, focus)
                    card(.critical, "Critical or Not?", "Six positions and a clock. Stop only when it matters.", "LAST", store.critical.last ?? "–", pick, focus)
                    card(.threats, "Spot threats", "Find what your opponent is about to do.", "DUE", String(store.dueThreats.count), pick, focus)
                    card(.finish, "Finish it", "One winning position at a time. You can take moves back.", "DUE", String(store.dueFinishes.count), pick, focus)
                }
                .padding(16)
            }
        }
        .background(Theme.bg)
        .toolbar(.hidden, for: .navigationBar)
    }

    private func card(_ to: Route, _ title: String, _ what: String, _ label: String, _ value: String, _ pick: Route?, _ focus: Habit?) -> some View {
        NavigationLink(value: to) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    if to == pick {
                        Text(focus != nil ? "YOUR FOCUS" : "BEST FOR YOUR BIGGEST LEAK").font(Theme.label).tracking(0.8).foregroundStyle(Theme.amber)
                    }
                    Text(title).font(Theme.title(22)).foregroundStyle(.white)
                    Text(what).font(.app(size: 13.5)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(spacing: 6) {
                    Flaps(text: value, size: 20)
                    Text(label).font(.app(size: 10, weight: .heavy)).tracking(1).foregroundStyle(Theme.muted)
                }
                .accessibilityElement(children: .ignore).accessibilityLabel("\(label.capitalized): \(value)")
            }
            .multilineTextAlignment(.leading)
            .padding(14).contentShape(Rectangle())
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.amber.opacity(to == pick ? 0.6 : 0), lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

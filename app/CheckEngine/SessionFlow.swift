import SwiftUI

/// Today's guided session: your last loss, puzzles, threats, a game to finish and opening lines, one after the other.
@MainActor
final class SessionFlow: ObservableObject {
    static let shared = SessionFlow()

    enum Step: Hashable {
        case loss(String), puzzles, threats, finish, openings, closer, critical
        var title: String {
            switch self { case .loss: "Your last loss"; case .puzzles: "Puzzles"; case .threats: "Threats"; case .finish: "Finish it"; case .openings: "Openings"; case .closer: "Closer"; case .critical: "Critical or Not?" }
        }
    }

    /// Kept short enough for about 15 minutes in all.
    nonisolated static let puzzles = 6, threats = 3, openings = 3

    @Published private(set) var steps: [Step] = []
    @Published private(set) var index = 0
    @Published private(set) var done: Set<Int> = []      // the parts you finished, not the ones you skipped
    @AppStorage("sessionDay") private var sessionDay = ""
    @AppStorage("lastLossSeen") private var lossSeen = ""

    var stepDone: Bool { done.contains(index) }
    /// Whether any of it was training. Looking at your last loss only counts when there was nothing else to do.
    private var trained: Bool {
        steps.indices.contains { i in if case .loss = steps[i], steps.count > 1 { return false }; return done.contains(i) }
    }
    var active: Bool { !steps.isEmpty }
    var current: Step? { steps.indices.contains(index) ? steps[index] : nil }
    var next: Step? { steps.indices.contains(index + 1) ? steps[index + 1] : nil }
    var finishedToday: Bool { sessionDay == AppStore.day() }

    func plan(_ store: AppStore) -> [Step] {
        var want: [Step] = [.puzzles, .threats, .finish]
        if let f = store.loop.focus, !f.isUp() { want = f.habit.drills }     // two weeks around one habit
        if let h = store.loop.refresher(), let d = h.drills.first, !want.contains(d) { want.append(d) }
        return (lastLoss(store).map { [.loss($0)] } ?? []) + (want + [.openings]).filter { has($0, store) }
    }
    private func has(_ s: Step, _ store: AppStore) -> Bool {
        switch s {
        case .loss: true
        case .puzzles: store.cards.values.contains { $0.kind == .move && $0.line?.skip != true }
        case .threats: !store.dueThreats.isEmpty
        case .finish: !store.dueFinishes.isEmpty
        case .openings: !store.dueOpenings.isEmpty
        case .closer: !store.closer.done && !store.closerPool.isEmpty
        case .critical: store.hasCritical
        }
    }
    /// How much of it there is today, e.g. "6 puzzles".
    func amount(_ s: Step, _ store: AppStore) -> String {
        func n(_ k: Int, _ what: String) -> String { "\(k) \(what)\(k == 1 ? "" : "s")" }
        return switch s {
        case .loss: "a quick look"
        case .puzzles: n(Self.puzzles, "puzzle")
        case .threats: n(min(Self.threats, store.dueThreats.count), "threat")
        case .finish: "1 game"
        case .openings: n(min(Self.openings, store.dueOpenings.count), "line")
        case .closer: "rung \(store.closer.rung)"
        case .critical: n(CriticalRound.size, "position")
        }
    }

    /// Your newest loss from the last three days, unless a session has already been through it.
    private func lastLoss(_ store: AppStore) -> String? {
        let r = store.reports.values.filter { $0.result == "loss" && $0.timeClass == store.goalSpeed && $0.ended > Date().addingTimeInterval(-3 * 86400) }
            .max { $0.ended < $1.ended }
        return r?.id == lossSeen ? nil : r?.id
    }

    func describe(_ store: AppStore) -> String {
        let parts = plan(store).map { s -> String in
            switch s {
            case .loss: return "your last loss"
            case .puzzles: return "\(Self.puzzles) puzzles"
            case .threats: let n = min(Self.threats, store.dueThreats.count); return "\(n) threat\(n == 1 ? "" : "s")"
            case .finish: return "a game to finish"
            case .closer: return "rung \(store.closer.rung) of Closer"
            case .critical: return "a round of Critical or Not?"
            case .openings: let n = min(Self.openings, store.dueOpenings.count); return "\(n) opening line\(n == 1 ? "" : "s")"
            }
        }
        guard let last = parts.last else { return "Your session is ready once some games are reviewed" }
        let text = parts.count == 1 ? last : parts.dropLast().joined(separator: ", ") + " and " + last
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    func start(_ store: AppStore) {
        let p = plan(store)
        guard !p.isEmpty else { return }
        steps = p; index = 0; done = []
        open()
    }

    /// Takes you to the step you're on.
    func open(restart: Bool = true) {
        guard let s = current else { return }
        let r = Router.shared
        if restart { done.remove(index) }
        switch s {
        case .loss(let id): lossSeen = id; r.todayPath = [.report(id)]; r.tab = .today; done.insert(index)
        case .puzzles: r.puzzlesPath = []; r.tab = .puzzles; if restart { r.startSession = true }
        case .threats: r.puzzlesPath = [.threats]; r.tab = .puzzles
        case .finish: r.puzzlesPath = [.finish]; r.tab = .puzzles
        case .closer: r.puzzlesPath = [.closer]; r.tab = .puzzles
        case .critical: r.puzzlesPath = [.critical]; r.tab = .puzzles
        case .openings: if restart { r.startReview = true }; r.tab = .openings
        }
    }

    /// Called by a screen when its part is finished. Does nothing outside a session.
    func finished(_ s: Step) { if current == s { done.insert(index) } }

    func advance() {
        if next != nil { index += 1; open(); return }
        if trained { sessionDay = AppStore.day(); AppStore.shared.markTrained() }
        end()
        Router.shared.todayPath = []; Router.shared.puzzlesPath = []; Router.shared.tab = .today
    }
    func end() { steps = []; index = 0; done = [] }
    /// For a change of player.
    func forget() { end(); sessionDay = ""; lossSeen = "" }
}

/// Sits above the tab bar during a session: where you are, and on to the next part.
struct SessionBar: View {
    @ObservedObject private var flow = SessionFlow.shared
    var body: some View {
        if let s = flow.current {
            HStack(spacing: 12) {
                Button { flow.end() } label: {
                    Image(systemName: "xmark").font(.app(size: 13, weight: .bold)).foregroundStyle(Theme.dim).frame(width: 32, height: 40).contentShape(Rectangle())
                }
                .accessibilityLabel("End session")
                Button { flow.open(restart: false) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(s.title) · \(flow.index + 1) of \(flow.steps.count)").font(.app(size: 13.5, weight: .bold)).foregroundStyle(.white)
                        HStack(spacing: 4) {
                            ForEach(flow.steps.indices, id: \.self) { i in
                                Capsule().fill(flow.done.contains(i) ? Theme.green : i == flow.index ? Theme.amber : Theme.card2).frame(height: 4)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Session: \(s.title), part \(flow.index + 1) of \(flow.steps.count)")
                Button { flow.advance() } label: {
                    Text(flow.next == nil ? "Finish" : flow.stepDone ? "Next" : "Skip part").font(.app(size: 14, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 84).padding(.vertical, 9)
                        .background(flow.stepDone ? Theme.green : Theme.card2, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Theme.card)
            .overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }
        }
    }
}

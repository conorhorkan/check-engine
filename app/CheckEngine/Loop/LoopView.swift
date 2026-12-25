import SwiftUI

/// One focus and one number: what costs you the most, how the two weeks are going, and whether they worked.
struct LoopView: View {
    @EnvironmentObject private var store: AppStore
    @ObservedObject private var flow = SessionFlow.shared
    @State private var choosing = false
    @State private var changing = false

    var body: some View {
        VStack(spacing: 0) {
            if choosing { choose }
            else if let f = store.loop.focus { if f.isUp() { verdict(f) } else { day(f) } }
            else { found }
        }
        .background(Theme.bg)
        .toolbar(.hidden, for: .navigationBar)
    }

    /// Header, content that scrolls if it must, and buttons that stay put.
    private func page<C: View, B: View>(_ label: String, _ title: String, @ViewBuilder _ content: () -> C, @ViewBuilder buttons: () -> B) -> some View {
        VStack(spacing: 0) {
            ScreenHeader(label: label, title: title).padding(.horizontal, 16)
            ScrollView { VStack(alignment: .leading, spacing: 14) { content() }.padding(.horizontal, 16).padding(.vertical, 16) }
            VStack(spacing: 8) { buttons() }.padding(.horizontal, 16).padding(.bottom, 10)
        }
    }
    private func say(_ s: String, quiet: Bool = false) -> some View {
        Text(s).font(.app(size: 17)).foregroundStyle(quiet ? Theme.muted : .white).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: what it found

    @ViewBuilder private var found: some View {
        if let l = store.leaks, let h = l.order.first {
            let t = Tally(h, l.games)
            page("YOUR BIGGEST LEAK", h.leak) {
                Flaps(text: h.show(t.rate), size: 58).frame(maxWidth: .infinity).padding(.vertical, 18)
                say(evidence(h, t, l.games.count))
                say(cost(h, l.points), quiet: true)
                say("For two weeks, every session is built around this. Then your real games decide if it worked.", quiet: true)
            } buttons: {
                PrimaryButton(title: "Start two weeks") { store.startFocus(h) }
                Button("Pick a different focus") { choosing = true }.buttonStyle(SecondaryStyle())
            }
        } else {
            let n = store.recentReviewed.count
            page("THE LOOP", n < 10 ? "Not enough games yet" : "No leak stands out") {
                say(n < 10 ? "This needs ten reviewed \(store.goalSpeed) games. You have \(n)." : "Nothing in your last \(n) \(store.goalSpeed) games is costing you enough to build two weeks around. Keep playing.", quiet: true)
            } buttons: {}
        }
    }
    private func evidence(_ h: Habit, _ t: Tally, _ games: Int) -> String {
        switch h {
        case .converting: "You were ahead in \(t.chances) of your last \(games) \(store.goalSpeed) games. You didn't win \(t.hits) of them."
        case .spotting: "In your last \(games) \(store.goalSpeed) games, one move was clearly best \(t.chances) times. You missed it \(t.hits) times."
        case .blunders: "That's how many you make a game, over your last \(games) \(store.goalSpeed) games."
        }
    }
    private func cost(_ h: Habit, _ p: [Habit: Double]) -> String {
        func n(_ d: Double) -> String { d == d.rounded() ? "\(Int(d))" : String(format: "%.1f", d) }
        let all = p.values.reduce(0, +), mine = n(p[h] ?? 0)
        return switch h {
        case .converting: "Those games cost you \(mine) of the \(n(all)) points you dropped."
        case .spotting: "Games lost that way cost you \(mine) of the \(n(all)) points you dropped."
        case .blunders: "Games lost to them, without ever being ahead, cost you \(mine) of the \(n(all)) points you dropped."
        }
    }

    private var choose: some View {
        page("TWO WEEKS", "Pick a focus") {
            ForEach(store.leaks?.order ?? Habit.allCases, id: \.self) { h in
                let t = Tally(h, store.recentReviewed)
                Button { store.startFocus(h); choosing = false } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(h.title).font(.app(size: 16, weight: .semibold)).foregroundStyle(.white)
                            Text(h.basis(t)).font(.app(size: 13)).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Flaps(text: h.show(t.rate), size: 20)
                    }
                    .padding(14).background(Theme.card, in: RoundedRectangle(cornerRadius: 14)).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } buttons: { Button("Back") { choosing = false }.buttonStyle(SecondaryStyle()) }
    }

    // MARK: during

    private func day(_ f: Loop.Focus) -> some View {
        let before = store.before(f), plan = flow.active ? flow.steps : flow.plan(store)
        return page("FOCUS · DAY \(f.day()) OF \(f.days)", f.habit.title) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("When you started").font(.app(size: 16, weight: .semibold)).foregroundStyle(.white)
                    Text("Goal \(f.habit.show(store.goal(f.habit, speed: f.speed, from: before)))").font(.app(size: 13)).foregroundStyle(Theme.muted)
                }
                Spacer()
                Flaps(text: f.habit.show(before.rate), size: 26)
            }
            .padding(14).background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            FocusDays(focus: f)
            say(f.habit.rule)
            VStack(spacing: 12) {
                ForEach(plan, id: \.self) { s in
                    HStack { Text(s.title).font(.app(size: 15, weight: .semibold)).foregroundStyle(.white); Spacer(); Text(flow.amount(s, store)).font(.app(size: 13)).foregroundStyle(Theme.muted) }
                }
            }
            .padding(14).background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        } buttons: {
            PrimaryButton(title: flow.active ? "Resume session" : flow.finishedToday ? "Train again" : "Start today's session") { if flow.active { flow.open(restart: false) } else { flow.start(store) } }
            Button("Change focus") { changing = true }.buttonStyle(SecondaryStyle())
                .confirmationDialog("This ends the two weeks early, with no result.", isPresented: $changing, titleVisibility: .visible) {
                    Button("Change focus", role: .destructive) { store.endFocus(worked: nil); choosing = true }
                    Button("Keep going", role: .cancel) {}
                }
        }
    }

    // MARK: did it work?

    @ViewBuilder private func verdict(_ f: Loop.Focus) -> some View {
        if store.analysing != nil || store.loading {
            page("THE TIME IS UP", "Checking your games") {
                if let a = store.analysing { AnalysisProgress(done: a.done, total: a.total, current: a.current) } else { ProgressView().tint(Theme.green) }
                say("The result needs all your newest games reviewed first.", quiet: true)
            } buttons: {}
        } else {
            let before = store.before(f), after = store.after(f), trained = store.trained(f)
            let v = store.verdict(f)
            page("\(f.days) DAYS DONE", title(v)) {
                compare("Before", before, f.habit)
                compare("After", after, f.habit)
                say(what(v, f, after, trained))
                say(then(v, f), quiet: true)
            } buttons: {
                switch v {
                case .working:
                    PrimaryButton(title: "Next focus") { store.endFocus(worked: true) }
                    Button("Two more weeks of this") { store.startFocus(f.habit) }.buttonStyle(SecondaryStyle())
                case .nothing: PrimaryButton(title: "Switch focus") { store.endFocus(worked: false) }
                case .early:
                    PrimaryButton(title: "Keep going for a week") { store.extendFocus() }
                    Button("Change focus") { store.endFocus(worked: nil); choosing = true }.buttonStyle(SecondaryStyle())
                }
            }
        }
    }
    private func compare(_ name: String, _ t: Tally, _ h: Habit) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.app(size: 16, weight: .semibold)).foregroundStyle(.white)
                Text(h.basis(t)).font(.app(size: 13)).foregroundStyle(Theme.muted)
            }
            Spacer()
            Flaps(text: t.chances == 0 ? "–" : h.show(t.rate), size: 26)
        }
        .padding(14).background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
    private func title(_ v: Verdict) -> String {
        switch v { case .working: "This is probably working"; case .nothing: "This did nothing"; case .early: "Too early to tell" }
    }
    private func what(_ v: Verdict, _ f: Loop.Focus, _ after: Tally, _ trained: Int) -> String {
        switch v {
        case .working: return "The change in your games is bigger than luck usually makes."
        case .nothing: return "You trained on \(trained) days and your games didn't get better. That's on the training, not on you."
        case .early(.fewGames):
            let n = after.chances
            switch f.habit {
            case .converting: return "You were ahead in only \(n) game\(n == 1 ? "" : "s") since you started. Whatever they show could be luck."
            case .spotting: return "Only \(n) big moment\(n == 1 ? " has" : "s have") come up since you started. Whatever they show could be luck."
            case .blunders: return "You've played only \(n) game\(n == 1 ? "" : "s") since you started. Whatever they show could be luck."
            }
        case .early(.fewDays): return "You trained on \(trained) day\(trained == 1 ? "" : "s"), so this wasn't a fair test either way."
        case .early(.leaning): return "It's heading the right way, but this much could still be luck."
        }
    }
    private func then(_ v: Verdict, _ f: Loop.Focus) -> String {
        switch v {
        case .working: return "Two weeks can't prove it, so it comes back in your sessions once a week."
        case .nothing: return "It's dropped, and the next focus comes from your newest games."
        case .early(.fewGames): return "There'll be an answer at about \(f.habit.enough)."
        case .early(.fewDays): return "Seven days of training is enough to judge."
        case .early(.leaning): return "Give it another week."
        }
    }
}

/// The last two weeks of a focus, a square a day: green when you trained, amber for today.
struct FocusDays: View {
    let focus: Loop.Focus
    @EnvironmentObject private var store: AppStore
    var body: some View {
        let today = focus.day()
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 7), spacing: 6) {
            ForEach(max(1, focus.days - 13)...focus.days, id: \.self) { n in
                let done = store.trainedOn.contains(AppStore.day(focus.date(n)))
                Text("\(n)").font(.app(size: 13, weight: n == today ? .bold : .regular).monospacedDigit())
                    .foregroundStyle(done ? Theme.winInk : n == today ? Color.black.opacity(0.85) : Theme.dim)
                    .frame(maxWidth: .infinity, minHeight: 32)
                    .background(done ? Theme.winBg : n == today ? Theme.amber : Theme.card2, in: RoundedRectangle(cornerRadius: 7))
                    .overlay { if done && n == today { RoundedRectangle(cornerRadius: 7).stroke(Theme.amber, lineWidth: 2) } }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Day \(today) of \(focus.days). You trained on \(store.trained(focus)).")
    }
}

import SwiftUI

/// First run: welcome → username (required) → import → Ask Claude key (optional) → goals + notifications.
struct OnboardingView: View {
    enum Step: Int { case welcome, username, importing, claude, goals }
    @EnvironmentObject private var store: AppStore
    @AppStorage("username") private var username = ""
    @AppStorage("onboarded") private var onboarded = false
    @State private var step = Step.welcome

    var body: some View {
        VStack(spacing: 0) {
            if step != .welcome {
                HStack(spacing: 6) {
                    ForEach(1..<5) { i in Capsule().fill(i <= step.rawValue ? Theme.green : Theme.card2).frame(height: 4) }
                }
                .padding(.horizontal, 20).padding(.top, 10)
            }
            Group {
                switch step {
                case .welcome: WelcomeStep { step = .username }
                case .username: UsernameStep { step = .importing }
                case .importing: ImportStep { step = .claude }
                case .claude: ClaudeKeyStep { step = .goals }
                case .goals: GoalsStep { onboarded = true }
                }
            }
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
        }
        .animation(.easeOut(duration: 0.25), value: step)
        .background(Theme.bg)
    }
}

private struct WelcomeStep: View {
    let next: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Spacer()
            Image("Knight").resizable().frame(width: 76, height: 76).clipShape(RoundedRectangle(cornerRadius: 18))
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) { ForEach(Array("YOUR").indices, id: \.self) { i in FlapCell(target: Array("YOUR")[i], delay: 0.2 + Double(i) * 0.08, size: 26) } }
                HStack(spacing: 4) { ForEach(Array("GAMES").indices, id: \.self) { i in FlapCell(target: Array("GAMES")[i], delay: 0.5 + Double(i) * 0.08, size: 26) } }
            }
            Text("A coach built from your own games.").font(Theme.title(30))
            VStack(alignment: .leading, spacing: 12) {
                feature("chart.bar.xaxis", "A report after every game", "Accuracy, every move graded, and the moment it turned.")
                feature("puzzlepiece", "Puzzles from your mistakes", "They come back until you stop making them.")
                feature("book", "An openings book that fits you", "Keeps your sound habits, fixes the leaky lines.")
            }
            Spacer()
            PrimaryButton(title: "Get started", action: next)
        }
        .padding(20)
    }
    private func feature(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.app(size: 18, weight: .semibold)).foregroundStyle(Theme.amber).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.app(size: 16, weight: .bold)).foregroundStyle(.white)
                Text(text).font(.app(size: 14)).foregroundStyle(Theme.muted)
            }
        }
    }
}

private struct UsernameStep: View {
    let next: () -> Void
    @EnvironmentObject private var store: AppStore
    @AppStorage("username") private var username = ""
    @State private var typed = ""
    @State private var checking = false
    @State private var error: String?
    @State private var found: ChessCom.Player?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Spacer()
            Text("Who do you play as on Chess.com?").font(Theme.title(31))
            Text("Check Engine reads your public games. No password needed.").font(.app(size: 15)).foregroundStyle(Theme.muted)
            TextField("", text: $typed, prompt: Text("Chess.com username").foregroundStyle(Theme.dim))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .font(.app(size: 17, weight: .semibold))
                .padding(.horizontal, 14).frame(height: 52)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(focused ? Theme.green : Theme.line, lineWidth: 2))
                .focused($focused).submitLabel(.search).onSubmit(check)
                .onChange(of: typed) { _, _ in found = nil; error = nil }
            if let error { Text(error).font(.app(size: 13)).foregroundStyle(Theme.red) }
            if let p = found {
                HStack(spacing: 12) {
                    AsyncImage(url: p.avatar.flatMap(URL.init)) { $0.resizable() } placeholder: { Image("Knight").resizable() }
                        .frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 10))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p.username).font(.app(size: 17, weight: .bold)).foregroundStyle(.white)
                        Text("Found on Chess.com").font(.app(size: 13)).foregroundStyle(Theme.green)
                    }
                    Spacer()
                }
                .padding(12).background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
            }
            Spacer()
            if let p = found {
                PrimaryButton(title: "That's me") {
                    let name = p.username.lowercased()
                    if name != username { store.reset() }   // this phone keeps its registration, which moves to the new player
                    username = name
                    next()
                }
            } else {
                Button(action: check) {
                    Group { if checking { ProgressView() } else { Text("Find me") } }
                        .font(.app(size: 17, weight: .bold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 52)
                        .background(Theme.green.opacity(typed.isEmpty ? 0.4 : 1), in: RoundedRectangle(cornerRadius: 12))
                }
                .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty || checking)
            }
        }
        .padding(20)
        .onAppear { typed = username }
    }

    private func check() {
        let name = typed.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !checking else { return }
        checking = true; error = nil
        Task {
            defer { checking = false }
            do { found = try await ChessCom.player(name) }
            catch ChessCom.Failure.notFound { error = "No Chess.com player called \(name)." }
            catch ChessCom.Failure.offline { error = "You're offline. Connect and try again." }
            catch { self.error = "Chess.com isn't answering. Try again in a minute." }
        }
    }
}

private struct ImportStep: View {
    let next: () -> Void
    @EnvironmentObject private var store: AppStore

    var body: some View {
        let analysed = store.reports.count
        VStack(alignment: .leading, spacing: 16) {
            Text("Reading your games").font(Theme.title(30)).padding(.top, 24)
            HStack {
                FlapStat(label: "GAMES", value: String(store.games.count), width: 4, size: 24)
                FlapStat(label: "ANALYZED", value: String(analysed), width: 3, size: 24)
            }
            .padding(.vertical, 14).background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
            VStack(alignment: .leading, spacing: 12) {
                task("Fetch a year of games from Chess.com", done: !store.games.isEmpty, active: store.loading)
                task("Review your recent games with Stockfish", done: !store.reports.isEmpty && store.analysing == nil, active: store.analysing != nil,
                     detail: store.analysing.map { "\($0.done) of \($0.total)" })
                task("Turn your mistakes into puzzles", done: !store.cards.isEmpty)
                task("Build your openings book", done: store.book != nil && store.book?.starter != true, active: store.bookProgress != nil)
                task("Set goals from your numbers", done: Goals.current(store) != nil)
            }
            .padding(14).background(Theme.card, in: RoundedRectangle(cornerRadius: 16))
            if let e = store.loadError { Text(e).font(.app(size: 13)).foregroundStyle(Theme.red) }
            Text("Openings use all your games. Puzzles use rapid and blitz. Goals follow rapid. You can change any of this in Settings.")
                .font(.app(size: 13)).foregroundStyle(Theme.dim)
            Spacer()
            Text(store.games.isEmpty ? "" : "You can carry on while older games are reviewed.").font(.app(size: 13)).foregroundStyle(Theme.muted)
            PrimaryButton(title: "Continue", color: store.games.isEmpty ? Theme.green.opacity(0.4) : Theme.green) { if !store.games.isEmpty { next() } }
        }
        .padding(20)
        .task { await store.refresh() }
    }

    private func task(_ t: String, done: Bool, active: Bool = false, detail: String? = nil) -> some View {
        HStack(spacing: 10) {
            Group {
                if done { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.green) }
                else if active { ProgressView().controlSize(.small).tint(Theme.green) }
                else { Image(systemName: "circle").foregroundStyle(Theme.dim) }
            }
            .frame(width: 20)
            Text(t).font(.app(size: 15)).foregroundStyle(done || active ? .white : Theme.muted)
            Spacer()
            if let detail { Text(detail).font(.app(size: 13).monospacedDigit()).foregroundStyle(Theme.muted) }
        }
    }
}

private struct ClaudeKeyStep: View {
    let next: () -> Void
    @State private var key = ""
    @State private var testing = false
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Spacer()
            Image(systemName: "sparkles").font(.app(size: 34)).foregroundStyle(Theme.amber)
            Text("Ask Claude (optional)").font(Theme.title(30))
            Text("Ask about the plans behind any opening position. It uses your own Anthropic API key, capped at $5 a month. Without a key, everything else works.")
                .font(.app(size: 15)).foregroundStyle(Theme.muted)
            KeyField(key: $key)
            if let error { Text(error).font(.app(size: 13)).foregroundStyle(Theme.red) }
            Text("Stored in this phone's Keychain. Only ever sent to api.anthropic.com.").font(.app(size: 12.5)).foregroundStyle(Theme.dim)
            Spacer()
            Button(action: save) {
                Group { if testing { ProgressView() } else { Text("Check and save") } }
                    .font(.app(size: 16, weight: .bold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(Theme.green.opacity(key.hasPrefix("sk-ant-") ? 1 : 0.4), in: RoundedRectangle(cornerRadius: 12))
            }
            .disabled(!key.hasPrefix("sk-ant-") || testing)
            Button("Skip for now", action: next).font(.app(size: 15, weight: .semibold)).foregroundStyle(Theme.muted).frame(maxWidth: .infinity)
        }
        .padding(20)
    }
    private func save() {
        testing = true; error = nil
        Task {
            if let problem = await Claude.test(key) { error = problem } else { next() }
            testing = false
        }
    }
}

struct KeyField: View {
    @Binding var key: String
    var body: some View {
        SecureField("", text: $key, prompt: Text("sk-ant-…").foregroundStyle(Theme.dim))
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .font(.app(size: 16, weight: .semibold).monospaced())
            .padding(.horizontal, 14).frame(height: 50)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(!key.isEmpty && !key.hasPrefix("sk-ant-") ? Theme.red : Theme.line, lineWidth: 2))
    }
}

private struct GoalsStep: View {
    let finish: () -> Void
    @EnvironmentObject private var store: AppStore
    var body: some View {
        let g = Goals.current(store)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Your road to \(g?.target.map(String.init) ?? "the next hundred")").font(Theme.title(30)).padding(.top, 24)
                Card {
                    if let g {
                        HStack {
                            Text("\(g.rating.map(String.init) ?? "–") → \(g.target.map(String.init) ?? "–")").font(.app(size: 26, weight: .bold).monospacedDigit()).foregroundStyle(.white)
                            Spacer()
                            Text(g.speed.uppercased()).font(Theme.label).foregroundStyle(Theme.muted)
                        }
                        line("Blunders a game", String(format: "%.1f", g.blunders.now), String(format: "%.1f", g.blunders.goal))
                        line("Clock used", "\(Int(g.clock.now))%", "\(Int(g.clock.goal))%")
                        line("Lost from better", "\(Int(g.lostFromBetter.now))%", "\(Int(g.lostFromBetter.goal))%")
                        if g.provisional { Text("Provisional: based on \(g.games) games so far.").font(.app(size: 12)).foregroundStyle(Theme.amber) }
                    } else {
                        Text("Your goals appear as Stockfish reviews your games. Rating target: the next round hundred.").font(.app(size: 14)).foregroundStyle(Theme.muted)
                    }
                }
                NotificationSwitches()
                PrimaryButton(title: "Start training") {
                    Task { _ = await Notifications.requestPermission(); Notifications.syncWithBackend(); finish() }
                }
            }
            .padding(20)
        }
    }
    private func line(_ n: String, _ now: String, _ goal: String) -> some View {
        HStack {
            Text(n).font(.app(size: 15)).foregroundStyle(Theme.muted)
            Spacer()
            Text(now).font(.app(size: 15, weight: .bold).monospacedDigit()).foregroundStyle(.white)
            Image(systemName: "arrow.right").font(.app(size: 10, weight: .bold)).foregroundStyle(Theme.dim)
            Text(goal).font(.app(size: 15, weight: .bold).monospacedDigit()).foregroundStyle(Theme.amber)
        }
    }
}

struct NotificationSwitches: View {
    @AppStorage("notifyReport") private var report = true
    @AppStorage("notifyBest") private var best = true
    @AppStorage("notifyGoal") private var goal = true
    @AppStorage("notifyReminder") private var reminder = true
    @AppStorage("notifyWeekly") private var weekly = true
    var body: some View {
        Card {
            SectionLabel(text: "NOTIFICATIONS")
            Toggle("Report after each game", isOn: $report)
            Toggle("New best rating", isOn: $best)
            Toggle("Goal progress", isOn: $goal)
            Toggle("Reminder at 7:30 PM if you haven't trained", isOn: $reminder)
            Toggle("Sunday summary", isOn: $weekly)
        }
        .font(.app(size: 15)).tint(Theme.green)
        .onChange(of: [report, best, goal, reminder, weekly]) { _, _ in Notifications.syncWithBackend() }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    @AppStorage("username") private var username = ""
    @AppStorage("onboarded") private var onboarded = false
    @AppStorage("speed") private var speed = "rapid"
    @AppStorage("puzzleSpeeds") private var puzzleSpeeds = "rapid,blitz"
    @AppStorage("openingSpeeds") private var openingSpeeds = "rapid,blitz,bullet,daily"
    @AppStorage("boardTheme") private var boardTheme = "green"
    @AppStorage("coordinates") private var coordinates = true
    @AppStorage("autoReply") private var autoReply = true
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var keyStatus: String?
    @State private var confirmDelete = false
    @State private var deleteLater = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Player") {
                    LabeledContent("Chess.com", value: username)
                    Button("Change player and set up again") { dismiss(); onboarded = false }
                }
                Section {
                    Picker("Goals and scoreboard", selection: $speed) {
                        Text("Bullet").tag("bullet"); Text("Blitz").tag("blitz"); Text("Rapid").tag("rapid")
                    }
                    speedToggles("Puzzles and reports", $puzzleSpeeds, ["bullet", "blitz", "rapid"])
                    speedToggles("Openings", $openingSpeeds, ["bullet", "blitz", "rapid", "daily"])
                } header: { Text("Games that count") } footer: { Text("Moves made with under 10 seconds left never become puzzles.") }
                Section {
                    Picker("Puzzles a day", selection: $store.dailyPuzzles) { ForEach([10, 20, 30, 50], id: \.self) { Text(String($0)).tag($0) } }
                } footer: { Text("The rest wait their turn. You can always do extra.") }
                Section("Board") {
                    Picker("Colors", selection: $boardTheme) { Text("Green").tag("green"); Text("Wood").tag("wood") }
                    Toggle("Coordinates", isOn: $coordinates)
                    Toggle("Opponent replies automatically in Openings", isOn: $autoReply)
                }
                Section { NotificationSwitches().listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
                Section {
                    if Claude.key != nil {
                        LabeledContent("Key", value: "Saved")
                        LabeledContent("This month", value: String(format: "$%.2f of $%d", Claude.spent, Int(Claude.monthlyCap)))
                        Button("Remove key", role: .destructive) { Claude.setKey(nil); keyStatus = "Removed." }
                    } else {
                        KeyField(key: $key)
                        Button("Check and save") { keyStatus = "Checking…"; Task { keyStatus = await Claude.test(key) ?? "Saved." } }
                            .disabled(!key.hasPrefix("sk-ant-"))
                    }
                    if let keyStatus { Text(keyStatus).font(.app(size: 13)).foregroundStyle(Theme.muted) }
                } header: { Text("Ask Claude") } footer: { Text("Your own Anthropic API key, kept in the Keychain. Capped at $5 a month.") }
                EngineCheck()
                Section {
                    Button("Review games again") { store.reviewAgain() }
                    Button("Delete my data", role: .destructive) { confirmDelete = true }
                } header: { Text("Data") } footer: { Text("Deleting removes everything on this phone and on the Check Engine server.") }
                Section("About") {
                    Link("Privacy policy", destination: URL(string: "https://conorhorkan.github.io/check-engine/privacy")!)
                    Link("Source code (GPL-3.0)", destination: URL(string: "https://github.com/conorhorkan/check-engine")!)
                    LabeledContent("Engine", value: "Stockfish 19 (GPL-3.0)")
                    LabeledContent("Opening names", value: "lichess-org/chess-openings")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Delete everything Check Engine stores about you?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    Task { await Notifications.inTurn { if await Backend.deleteEverything() { forget() } else { deleteLater = true } } }
                }
            }
            .alert("The server can't be reached", isPresented: $deleteLater) {
                Button("OK") { forget() }
            } message: { Text("Everything on this phone is deleted now. The server's copy goes the next time you open Check Engine online.") }
            .onChange(of: [speed, puzzleSpeeds]) { _, _ in Notifications.syncWithBackend(); store.startAnalysis() }
        }
        .presentationBackground(Theme.bg)
    }

    private func forget() { Claude.setKey(nil); store.reset(); onboarded = false; username = ""; dismiss() }

    private func speedToggles(_ title: String, _ value: Binding<String>, _ all: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.app(size: 15))
            HStack {
                ForEach(all, id: \.self) { s in
                    let on = value.wrappedValue.split(separator: ",").contains(Substring(s))
                    Button(s.capitalized) {
                        var set = Set(value.wrappedValue.split(separator: ",").map(String.init))
                        if on { set.remove(s) } else { set.insert(s) }
                        if !set.isEmpty { value.wrappedValue = all.filter(set.contains).joined(separator: ",") }
                    }
                    .font(.app(size: 13, weight: .bold)).foregroundStyle(on ? .white : Theme.muted)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(on ? Theme.green : Theme.card2, in: Capsule())
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// Runs Stockfish on the starting position so you can see the engine works on this phone.
private struct EngineCheck: View {
    @State private var result: String?
    @State private var running = false
    var body: some View {
        Section {
            Button(running ? "Thinking…" : "Test Stockfish") {
                running = true
                Task {
                    let a = await Stockfish.shared.analyse(depth: 20)
                    let score = a.mate.map { "mate in \($0)" } ?? String(format: "%+.2f", Double(a.cp ?? 0) / 100)
                    result = "\(Stockfish.shared.name): \(a.bestMove) (\(score)) at depth \(a.depth) in \(String(format: "%.1f", a.seconds))s"
                    running = false
                }
            }
            .disabled(running)
            if let result { Text(result).font(.app(size: 13).monospaced()).foregroundStyle(Theme.muted) }
        } header: { Text("Engine") } footer: { Text("Game analysis runs on this phone.") }
    }
}

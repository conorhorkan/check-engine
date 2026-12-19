import SwiftUI

/// First run: the Chess.com username is all the app needs. (Full onboarding comes later.)
struct UsernameView: View {
    @AppStorage("username") private var username = ""
    @State private var typed = ""
    @State private var checking = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Spacer()
            Image("Knight").resizable().frame(width: 72, height: 72).clipShape(RoundedRectangle(cornerRadius: 16))
            Text("Who do you play as on Chess.com?").font(Theme.title(31))
            Text("Check Engine reads your public games. No password needed.")
                .font(.system(size: 15)).foregroundStyle(Theme.muted)
            TextField("", text: $typed, prompt: Text("Chess.com username").foregroundStyle(Theme.dim))
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .font(.system(size: 17, weight: .semibold))
                .padding(.horizontal, 14).frame(height: 52)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(focused ? Theme.green : Theme.line, lineWidth: 2))
                .focused($focused).submitLabel(.continue).onSubmit(check)
            if let error { Text(error).font(.system(size: 13)).foregroundStyle(Theme.red) }
            Spacer()
            Button(action: check) {
                Group { if checking { ProgressView() } else { Text("Continue") } }
                    .font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                    .frame(maxWidth: .infinity).frame(height: 54)
                    .background(Theme.green.opacity(typed.isEmpty ? 0.4 : 1), in: RoundedRectangle(cornerRadius: 14))
            }
            .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty || checking)
        }
        .padding(20)
        .background(Theme.bg)
    }

    private func check() {
        let name = typed.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !checking else { return }
        checking = true; error = nil
        Task {
            defer { checking = false }
            do { username = try await ChessCom.player(name).username.lowercased() }
            catch ChessCom.Failure.notFound { error = "No Chess.com player called \(name)." }
            catch ChessCom.Failure.offline { error = "You're offline. Connect and try again." }
            catch { self.error = "Chess.com isn't answering. Try again in a minute." }
        }
    }
}

struct SettingsView: View {
    @AppStorage("username") private var username = ""
    @AppStorage("speed") private var speed = "rapid"
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Player") {
                    LabeledContent("Chess.com", value: username)
                    Button("Change player", role: .destructive) { dismiss(); username = "" }
                }
                Section {
                    Picker("Speed", selection: $speed) {
                        Text("Bullet").tag("bullet"); Text("Blitz").tag("blitz"); Text("Rapid").tag("rapid")
                    }
                    .pickerStyle(.segmented)
                } header: { Text("Scoreboard and goals follow") }
                EngineCheck()
                Section("About") {
                    Link("Privacy policy", destination: URL(string: "https://conorhorkan.github.io/check-engine/privacy")!)
                    Link("Source code (GPL-3.0)", destination: URL(string: "https://github.com/conorhorkan/check-engine")!)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationBackground(Theme.bg)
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
            if let result { Text(result).font(.system(size: 13).monospaced()).foregroundStyle(Theme.muted) }
        } header: { Text("Engine") } footer: { Text("Analysis runs on this phone. Nothing is sent anywhere.") }
    }
}

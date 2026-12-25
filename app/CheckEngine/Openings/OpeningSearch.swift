import SwiftUI

/// Every named opening the app knows the moves to, from Lichess's chess-openings names.
enum OpeningCatalog {
    static let lines: [String: String] = {
        guard let url = Bundle.main.url(forResource: "opening-lines", withExtension: "json"), let data = try? Data(contentsOf: url),
              let t = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return t
    }()
    static let names = lines.keys.sorted { ($0.count, $0) < ($1.count, $1) }   // the main opening before its variations
    static func line(_ name: String) -> [String] { (lines[name] ?? "").split(separator: " ").map(String.init) }

    /// Lowercase, without accents or punctuation: "Grünfeld" and "kings indian" both match.
    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).filter { $0.isLetter || $0.isNumber || $0 == " " }
    }
    private static let folded = names.map { ($0, fold($0)) }
    static func search(_ text: String) -> [String] {
        let words = fold(text).split(separator: " ")
        guard !words.isEmpty else { return [] }
        return folded.filter { f in words.allSatisfy { f.1.contains($0) } }.map(\.0)
    }
}

struct StarButton: View {
    @EnvironmentObject private var store: AppStore
    let name: String
    let white: Bool
    var body: some View {
        let on = store.isFavorite(name, white: white)
        Button { withAnimation(.snappy) { store.toggleFavorite(name, white: white) } } label: {
            Image(systemName: on ? "star.fill" : "star").font(.app(size: 16, weight: .semibold))
                .foregroundStyle(on ? Theme.amber : Theme.dim).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(on ? "Remove \(name) from favorites" : "Add \(name) to favorites")
    }
}

/// Search every opening: yours first, then the rest.
struct OpeningSearchSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State var white: Bool
    let open: (_ line: [String], _ white: Bool) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let yours = store.book?.openings.filter { $0.white == white && $0.games > 0 } ?? []
        let words = OpeningCatalog.fold(text).split(separator: " ")
        let mine = yours.filter { o in let n = OpeningCatalog.fold(o.name); return words.allSatisfy { n.contains($0) } }
        let others = OpeningCatalog.search(text).filter { n in !mine.contains { $0.name == n } }
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.dim)
                    TextField("", text: $text, prompt: Text("Search openings").foregroundStyle(Theme.dim))
                        .autocorrectionDisabled().textInputAutocapitalization(.never).focused($focused).submitLabel(.search)
                    if !text.isEmpty {
                        Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.dim) }
                            .buttonStyle(.plain).accessibilityLabel("Clear")
                    }
                }
                .font(.app(size: 16)).foregroundStyle(.white).padding(.horizontal, 12).frame(height: 44)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                Button("Done") { dismiss() }.font(.app(size: 16, weight: .semibold)).foregroundStyle(Theme.green)
            }
            Picker("You play", selection: $white) { Text("As White").tag(true); Text("As Black").tag(false) }.pickerStyle(.segmented)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !mine.isEmpty {
                        SectionLabel(text: "YOU PLAY THESE").padding(.vertical, 8)
                        ForEach(mine) { o in row(o.name, "\(o.games) games · \(Int(o.score.rounded()))%", o.line) }
                    }
                    if !others.isEmpty {
                        SectionLabel(text: "ALL OPENINGS").padding(.top, mine.isEmpty ? 8 : 20).padding(.bottom, 8)
                        ForEach(others.prefix(60), id: \.self) { n in row(n, nil, OpeningCatalog.line(n)) }
                    }
                    if mine.isEmpty && others.isEmpty {
                        Text(words.isEmpty ? "Type a name, like Caro-Kann or King's Indian." : "No opening by that name.")
                            .font(.app(size: 15)).foregroundStyle(Theme.muted).padding(.top, 16)
                    }
                }
            }
            .scrollDismissesKeyboard(.immediately)
        }
        .padding(16).background(Theme.bg).preferredColorScheme(.dark)
        .onAppear { focused = true }
    }

    private func row(_ name: String, _ detail: String?, _ line: [String]) -> some View {
        HStack(spacing: 4) {
            Button { open(line, white); dismiss() } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.app(size: 15, weight: .semibold)).foregroundStyle(.white).multilineTextAlignment(.leading)
                    if let detail { Text(detail).font(.app(size: 12.5)).foregroundStyle(Theme.muted) }
                }
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            StarButton(name: name, white: white)
        }
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
    }
}

import SwiftUI

/// Which games the list shows. `ahead` is the same +1.5 that Stats uses.
struct GameFilter: Hashable {
    enum Kind: String, CaseIterable { case all = "All", lost = "Losses", ahead = "Was ahead, didn't win" }
    var kind = Kind.all
    var speed = ""              // "" is every speed
    var opening = ""            // a family, e.g. "Sicilian Defense"
    var day: Date?

    func keeps(_ g: ChessCom.Game, _ r: GameReport?, username: String, _ cal: Calendar = .current) -> Bool {
        if !speed.isEmpty, g.time_class != speed { return false }
        if let day, !cal.isDate(g.ended, inSameDayAs: day) { return false }
        if !opening.isEmpty, r?.opening.map(OpeningNames.family) != opening { return false }
        switch kind {
        case .all: return true
        case .lost: return TodayModel.result(g.side(of: username).me) == .loss
        case .ahead: return r?.lostFromBetter == true
        }
    }
}

/// Every game from the last year, newest first. Any of them can be reviewed.
struct GamesView: View {
    @EnvironmentObject private var store: AppStore
    @EnvironmentObject private var router: Router
    @State private var filter: GameFilter
    @State private var rows: [TodayModel.Row] = []
    @State private var openings: [(name: String, count: Int)] = []

    init(day: Date? = nil, speed: String = "") { _filter = State(initialValue: GameFilter(speed: speed, day: day)) }

    private struct Month: Identifiable { let id: String; let rows: [TodayModel.Row] }
    private var months: [Month] {
        var out: [(String, [TodayModel.Row])] = []
        for r in rows {
            let m = r.ended.formatted(.dateTime.month(.wide).year()).uppercased()
            if out.last?.0 == m { out[out.count - 1].1.append(r) } else { out.append((m, [r])) }
        }
        return out.map { Month(id: $0.0, rows: $0.1) }
    }

    var body: some View {
        VStack(spacing: 10) {
            ScreenHeader(label: label, title: filter.day.map { $0.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()) } ?? "Your games").padding(.horizontal, 16)
            HStack {
                FlapStat(label: "WON", value: count(.win), width: 4)
                FlapStat(label: "LOST", value: count(.loss), width: 4)
                FlapStat(label: "DRAWN", value: count(.draw), width: 3)
            }
            .padding(.horizontal, 16).padding(.vertical, 4)
            chips
            if rows.isEmpty { empty } else { list }
        }
        .background(Theme.bg)
        .toolbar(.hidden, for: .navigationBar)
        .onAppear(perform: load)
        .onChange(of: filter) { _, _ in load() }
        .onChange(of: store.games.count) { _, _ in load() }
        .onChange(of: store.reports.count) { _, _ in load() }
    }

    private var label: String {
        "\(rows.count) \(filter.speed.isEmpty ? "" : filter.speed.uppercased() + " ")GAME\(rows.count == 1 ? "" : "S")\(needsReview ? " · REVIEWED ONLY" : "")"
    }
    /// These two can only be told from a review.
    private var needsReview: Bool { filter.kind == .ahead || !filter.opening.isEmpty }
    private func count(_ r: TodayModel.Row.Result) -> String { String(rows.filter { $0.result == r }.count) }

    private func load() {
        rows = TodayModel.rows(store.games, username: store.username) { filter.keeps($0, store.reports[$0.url], username: store.username) }
        let names = store.games.compactMap { store.reports[$0.url]?.opening.map(OpeningNames.family) }
        openings = Dictionary(grouping: names) { $0 }.map { (name: $0.key, count: $0.value.count) }.sorted { ($1.count, $0.name) < ($0.count, $1.name) }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let d = filter.day {
                    Button { filter.day = nil } label: { chip(d.formatted(.dateTime.month(.abbreviated).day()), on: true, icon: "xmark") }
                        .accessibilityLabel("Show every day")
                }
                ForEach(GameFilter.Kind.allCases, id: \.self) { k in
                    Button { filter.kind = k } label: { chip(k.rawValue, on: filter.kind == k) }
                        .accessibilityAddTraits(filter.kind == k ? .isSelected : [])
                }
                Menu {
                    Picker("Opening", selection: $filter.opening) {
                        Text("Any opening").tag("")
                        ForEach(openings, id: \.name) { Text("\($0.name) (\($0.count))").tag($0.name) }
                    }
                } label: { chip(filter.opening.isEmpty ? "Opening" : filter.opening, on: !filter.opening.isEmpty, icon: "chevron.down") }
                Menu {
                    Picker("Speed", selection: $filter.speed) {
                        Text("Any speed").tag("")
                        ForEach(["rapid", "blitz", "bullet", "daily"], id: \.self) { Text($0.capitalized).tag($0) }
                    }
                } label: { chip(filter.speed.isEmpty ? "Speed" : filter.speed.capitalized, on: !filter.speed.isEmpty, icon: "chevron.down") }
            }
            .padding(.horizontal, 16)
        }
        .buttonStyle(.plain)
    }
    private func chip(_ text: String, on: Bool, icon: String? = nil) -> some View {
        HStack(spacing: 5) {
            Text(text).font(.app(size: 13.5, weight: .bold)).lineLimit(1)
            if let icon { Image(systemName: icon).font(.app(size: 9, weight: .heavy)) }
        }
        .foregroundStyle(on ? .black : .white).fixedSize()
        .padding(.horizontal, 13).padding(.vertical, 9)
        .background(on ? Theme.amber : Theme.card, in: Capsule())
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(months) { m in
                    SectionLabel(text: m.id).padding(.top, 14).padding(.bottom, 8).padding(.leading, 2)
                    ForEach(m.rows) { r in
                        VStack(spacing: 0) {
                            if r.id != m.rows.first?.id { Divider().overlay(Theme.line) }
                            Button { open(r.id) } label: { RecentRow(row: r, unread: store.unread.contains(r.id), status: store.reports[r.id] == nil ? "Tap to review" : nil) }
                                .buttonStyle(.plain)
                        }
                        .background(Theme.card, in: UnevenRoundedRectangle(topLeadingRadius: r.id == m.rows.first?.id ? 14 : 0, bottomLeadingRadius: r.id == m.rows.last?.id ? 14 : 0,
                                                                          bottomTrailingRadius: r.id == m.rows.last?.id ? 14 : 0, topTrailingRadius: r.id == m.rows.first?.id ? 14 : 0))
                    }
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 24)
        }
    }

    /// A game without a review goes to the front of Stockfish's queue; the report fills in when it's done.
    private func open(_ id: String) {
        store.reviewFirst(id)
        router.todayPath.append(.report(id))
    }

    private var empty: some View {
        VStack {
            Card {
                Text("No games here").font(Theme.title(22))
                Text(needsReview ? "Only reviewed games can show up with this filter. Tap any game to have Stockfish review it." : "Nothing matches these filters.")
                    .font(.app(size: 15)).foregroundStyle(Theme.muted)
                if filter != GameFilter() { Button("Show all games") { filter = GameFilter() }.buttonStyle(SecondaryStyle(primary: true)) }
            }
            .padding(16)
            Spacer()
        }
    }
}

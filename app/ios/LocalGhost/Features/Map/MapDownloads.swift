import Observation
import SwiftUI

nonisolated struct MapCountry: Decodable, Sendable, Equatable, Identifiable {
  let code: String
  let name: String
  let streets: Int
  let major: Int
  let coast: Int
  let bytes: Int64
  var id: String { code }
  var isEmpty: Bool { streets + major + coast == 0 }

  private enum CodingKeys: String, CodingKey { case code, name, streets, major, coast, bytes }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    code = try v.decode(String.self, forKey: .code)
    name = v.text(.name)
    streets = v.count(.streets)
    major = v.count(.major)
    coast = v.count(.coast)
    bytes = v.whole(.bytes)
  }

  var line: String {
    if isEmpty { return "nothing on the box for it" }
    let parts = [(streets, "streets"), (major, "main"), (coast, "coast")].filter { $0.0 > 0 }
      .map { "\($0.0.formatted(.number.locale(DayWords.british))) \($0.1)" }
    return (parts + [MapDownloadsModel.size(bytes)]).joined(separator: " · ")
  }
}

private nonisolated struct CountryList: Decodable, Sendable {
  let countries: [MapCountry]
  private enum CodingKeys: String, CodingKey { case countries }
  init(from decoder: Decoder) throws { countries = try decoder.container(keyedBy: CodingKeys.self).many(.countries) }
}

/// One country's tiles, by their place in the indexes.
nonisolated struct CountryTiles: Decodable, Sendable {
  let fine: [Int]
  let majorKeys: [Int]
  let coastKeys: [Int]

  private enum CodingKeys: String, CodingKey { case fine, majorKeys, coastKeys }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    fine = v.many(.fine)
    majorKeys = v.many(.majorKeys)
    coastKeys = v.many(.coastKeys)
  }

  enum Tile: Sendable, Equatable {
    case land(Int)
    case road(RoadTiles.Key)
  }

  /// The coast and the main roads first, so the country is there before its streets are.
  var tiles: [Tile] {
    coastKeys.filter { $0 >= 0 && $0 < LandTiles.columns * LandTiles.rows }.map(Tile.land)
      + majorKeys.filter { $0 >= 0 && $0 < LandTiles.columns * LandTiles.rows }
      .map { .road(RoadTiles.Key(level: 1, x: $0 % LandTiles.columns, y: $0 / LandTiles.columns)) }
      + fine.filter { $0 >= 0 && $0 < RoadTiles.fineColumns * RoadTiles.fineRows }
      .map { .road(RoadTiles.Key(level: 0, x: $0 % RoadTiles.fineColumns, y: $0 / RoadTiles.fineColumns)) }
  }
}

/// Whole countries kept on the iPhone, so the map draws with the box out of reach. A download runs
/// while the app is open and picks up where it stopped: a tile already here is not asked for.
@MainActor
@Observable
final class MapDownloadsModel {
  private(set) var countries: [MapCountry] = []
  private(set) var load: BoxListLoad = .loading
  private(set) var kept: Int64 = 0
  private(set) var running: String?
  private(set) var line = ""

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private let store: MapStore
  @ObservationIgnored private var task: Task<Void, Never>?

  init(client: @escaping @MainActor () throws -> any BoxRequesting, store: MapStore = .shared) {
    self.client = client
    self.store = store
  }

  nonisolated static func size(_ bytes: Int64) -> String {
    bytes < 1_000_000_000 ? "\(max(bytes / 1_000_000, bytes > 0 ? 1 : 0)) MB" : String(format: "%.1f GB", Double(bytes) / 1e9)
  }

  func refresh() async {
    kept = await store.size()
    do {
      let list: CountryList = try await client().getJSON("/v1/geo/countries")
      countries = list.countries
      load = .loaded
    } catch {
      if countries.isEmpty { load = .failed("The box did not answer: it may be locked, or the session ended.") }
    }
  }

  func start(_ country: MapCountry) {
    guard running == nil else { return }
    running = country.code
    task = Task {
      await download(country)
      running = nil
      kept = await store.size()
    }
  }

  func stop() { task?.cancel() }

  func clear() async {
    stop()
    await store.clear()
    kept = await store.size()
    line = "The maps on this iPhone are gone; the box still has them."
  }

  func download(_ country: MapCountry) async {
    line = "\(country.name): asking the box what it holds…"
    guard let list: CountryTiles = try? await client().getJSON(BoxPath.make("/v1/geo/country", [("code", country.code)])) else {
      line = "\(country.name): the box did not answer."
      return
    }
    let tiles = list.tiles
    var done = 0, missed = 0
    for one in tiles {
      if Task.isCancelled {
        line = "\(country.name): stopped at \(done) of \(tiles.count) tiles. Tap it again to go on."
        return
      }
      let name: String
      let data: Data?
      switch one {
      case .land(let cell):
        name = MapStore.land(cell)
        data = await store.has(name) ? nil : try? await client().mapLandTile(cell)
      case .road(let key):
        name = MapStore.road(key)
        data = await store.has(name) ? nil : try? await client().mapRoadTile(key)
      }
      if let data {
        await store.write(name, data)
        missed = 0
      } else if await !store.has(name) {
        missed += 1
        if missed >= 5 {
          line = "\(country.name): the box stopped answering at \(done) of \(tiles.count) tiles. Tap it again to go on."
          return
        }
        continue
      }
      done += 1
      if done % 10 == 0 { line = "\(country.name): \(done) of \(tiles.count) tiles" }
    }
    line = done == tiles.count
      ? "\(country.name): all \(tiles.count) tiles on this iPhone."
      : "\(country.name): \(done) of \(tiles.count) tiles; the box did not hand over the rest."
  }
}

struct MapDownloadsView: View {
  @Environment(GhostTheme.self) private var theme
  @Environment(\.dismiss) private var dismiss
  @State private var model: MapDownloadsModel
  @State private var filter = ""
  @State private var clearing = false

  init(client: @escaping @MainActor () throws -> any BoxRequesting) {
    _model = State(initialValue: MapDownloadsModel(client: client))
  }

  private var shown: [MapCountry] {
    let text = filter.trimmingCharacters(in: .whitespaces)
    return text.isEmpty ? model.countries
      : model.countries.filter { $0.name.localizedCaseInsensitiveContains(text) || $0.code.caseInsensitiveCompare(text) == .orderedSame }
  }

  var body: some View {
    GhostScreen {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          Button("‹ map") { dismiss() }.font(theme.font(.callout)).foregroundStyle(theme.accent).frame(minHeight: 32)
          TerminalSectionLabel(text: "Maps on this iPhone")
          small("What you look at is kept as you look. A whole country can be fetched ahead, so the map draws with the box "
            + "out of reach. It comes from your box, while this page is open.")
          small("\(MapDownloadsModel.size(model.kept)) kept now")
          if !model.line.isEmpty { small(model.line, theme.accent) }
          if model.running != nil { GhostButton(title: "Stop") { model.stop() } }
          if model.kept > 0, model.running == nil {
            GhostButton(title: clearing ? "Delete the kept maps, sure" : "Delete the kept maps", wrapsTitle: true) {
              if clearing { Task { await model.clear() } }
              clearing.toggle()
            }
          }
          switch model.load {
          case .loading: BoxAsking()
          case .failed(let why): GhostErrorBanner(message: why)
          case .loaded:
            if model.countries.isEmpty {
              small("The box has no world file, so there is nothing to pick from.")
            } else {
              TextField("", text: $filter, prompt: Text("find a country").foregroundStyle(theme.textDim))
                .font(theme.font(.callout))
                .autocorrectionDisabled()
                .padding(10)
                .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
              ForEach(shown) { country in
                Button { model.start(country) } label: {
                  VStack(alignment: .leading, spacing: 3) {
                    Text(country.name).font(theme.font(.callout)).foregroundStyle(country.isEmpty ? theme.textDim : theme.accent)
                    small(country.line)
                  }
                  .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(country.isEmpty || model.running != nil)
              }
            }
          }
        }
        .foregroundStyle(theme.text)
        .padding(20)
      }
    }
    .task { await model.refresh() }
    .onDisappear { model.stop() }
  }

  private func small(_ words: String, _ colour: Color? = nil) -> some View {
    Text(words).font(theme.font(.caption)).foregroundStyle(colour ?? theme.textDim)
  }
}

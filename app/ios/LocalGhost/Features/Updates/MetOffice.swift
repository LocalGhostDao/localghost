import SwiftUI

/// `/v1/weather/metoffice`: whether the box has a key, its order, how the pulls go, where it
/// thinks home is. The key itself is never read back.
nonisolated struct MetOfficeState: Decodable, Sendable, Equatable {
  let ok: Bool
  let why: String
  let hasKey: Bool
  let order: String
  let lastRun: String
  let error: String
  let skipped: String
  let homeKnown: Bool
  let homeNear: String
  let homeRegion: String
  let homeNote: String

  private enum Outer: String, CodingKey { case ok, why, metoffice, home }
  private enum Key: String, CodingKey { case set, order, model }
  private nonisolated struct Model: Decodable { let run: String?; let skipped: String?; let error: String? }
  private nonisolated struct Home: Decodable { let known: Bool?; let near: String?; let region: String?; let note: String? }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: Outer.self)
    ok = v.flag(.ok)
    why = v.text(.why)
    let key = try? v.nestedContainer(keyedBy: Key.self, forKey: .metoffice)
    hasKey = key?.flag(.set) ?? false
    order = key?.text(.order) ?? ""
    let model: Model? = key?.maybe(.model)
    lastRun = model?.run ?? ""
    skipped = model?.skipped ?? ""
    error = model?.error ?? ""
    let home: Home? = v.maybe(.home)
    homeKnown = home?.known ?? false
    homeNear = home?.near ?? ""
    homeRegion = home?.region ?? ""
    homeNote = home?.note ?? ""
  }

  var line: String {
    guard hasKey else { return "no key yet · the box forecasts from the free models (IFS, ICON, GFS) without it" }
    let state = !error.isEmpty ? error : !lastRun.isEmpty ? "last run \(lastRun)" : !skipped.isEmpty ? skipped : "not pulled yet"
    return "key set · order \(order) · \(state)"
  }

  var home: String {
    if homeKnown, !homeNear.isEmpty { return "home, by the trail's nights: near \(homeNear) · give the order a region of about \(homeRegion)" }
    return homeKnown ? "home, by the trail's nights: a region of about \(homeRegion)" : homeNote
  }
}

private nonisolated struct MetOfficeBody: Encodable, Sendable {
  let key: String
  let order: String
}

struct MetOfficeView: View {
  @Environment(GhostTheme.self) private var theme
  @State private var state: MetOfficeState?
  @State private var asked = false
  @State private var key = ""
  @State private var order = ""
  @State private var busy = false
  @State private var result = ""
  let client: @MainActor () throws -> any BoxRequesting

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      small(state?.line ?? (asked ? "The box did not answer." : "asking the box…"))
      if let home = state?.home, !home.isEmpty { small(home) }
      VStack(alignment: .leading, spacing: 8) {
        Text("DATAHUB API KEY").font(theme.font(.caption)).foregroundStyle(theme.accentDim)
        SecureField("", text: $key, prompt: Text(state?.hasKey == true ? "a new key" : "datahub.metoffice.gov.uk")
          .foregroundStyle(theme.textDim))
          .font(theme.font(.callout))
          .textInputAutocapitalization(.never)
          .padding(14)
          .overlay { RoundedRectangle(cornerRadius: 12).stroke(theme.border, lineWidth: 1) }
          .accessibilityLabel("DataHub API key")
      }
      GhostTextField(label: "The order's name", placeholder: "lower case, hyphens for spaces", text: $order)
      // a key is never shown back, so with one on the box the order may change on its own
      GhostButton(title: busy ? "Saving…" : "Save", wrapsTitle: true) { Task { await save(key: trimmed(key), order: trimmed(order)) } }
        .disabled(busy || trimmed(order).isEmpty || (trimmed(key).isEmpty && state?.hasKey != true))
      if state?.hasKey == true {
        GhostButton(title: "Forget the key", wrapsTitle: true) { Task { await save(key: "", order: "") } }
          .disabled(busy)
      }
      if !result.isEmpty { small(result) }
      small("The key goes to your box and nowhere else. Make the order on the site: UK 2 km, latitude-longitude, "
        + "a region around home, hourly to 48 h.")
    }
    .task {
      state = try? await client().getJSON("/v1/weather/metoffice")
      asked = true
      if order.isEmpty { order = state?.order ?? "" }
    }
  }

  private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

  private func small(_ words: String) -> some View {
    Text(words).font(theme.font(.caption)).foregroundStyle(theme.textDim).fixedSize(horizontal: false, vertical: true)
  }

  private func save(key newKey: String, order newOrder: String) async {
    busy = true
    defer { busy = false }
    do {
      let answer: MetOfficeState = try await client().postJSON(
        "/v1/weather/metoffice", body: MetOfficeBody(key: newKey, order: newOrder)
      )
      guard answer.ok else {
        result = answer.why.isEmpty ? "The box said no." : answer.why
        return
      }
      state = answer
      key = ""
      if newOrder.isEmpty { order = "" }
      result = newOrder.isEmpty ? "Forgotten." : "Kept on the box; the first pull follows within the hour."
    } catch { result = error.localizedDescription }
  }
}

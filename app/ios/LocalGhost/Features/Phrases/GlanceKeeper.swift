import Foundation
import WidgetKit

/// The app's side of the widget: leaves it what the box said, and tells iOS to draw it again.
@MainActor
enum GlanceKeeper {
  /// Whether a LocalGhost widget is on a Home or a Lock Screen; read when the app leaves the screen.
  nonisolated static let placedKey = "glance.placed"
  private static let every: Int64 = 300

  static func redraw() { WidgetCenter.shared.reloadAllTimelines() }

  static func notePlaced() async {
    let placed = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
      WidgetCenter.shared.getCurrentConfigurations { @Sendable result in
        done.resume(returning: ((try? result.get()) ?? []).isEmpty == false)
      }
    }
    UserDefaults.standard.set(placed, forKey: placedKey)
  }

  /// Home was read: what the widget shows of it, at most every five minutes.
  static func keep(_ home: HomeSnapshot?, _ weather: HomeWeather?, now: Date = Date(), file: URL? = GlanceStore.file, redraw: () -> Void = { GlanceKeeper.redraw() }) {
    let old = GlanceStore.brief(at: file)
    let seconds = Int64(now.timeIntervalSince1970)
    let firstWeather = old?.weather.isEmpty == true && weather.map(weatherLine)?.isEmpty == false
    guard let home, old == nil || seconds - (old?.at ?? 0) >= every || firstWeather else { return }
    GlanceStore.keep(brief(home, weather, after: old, now: seconds), at: file)
    redraw()
  }

  static func brief(_ home: HomeSnapshot, _ weather: HomeWeather?, after old: GlanceBrief?, now: Int64) -> GlanceBrief {
    let line = weather.map(weatherLine) ?? ""
    let prices = ["BTC", "ETH"].compactMap { symbol -> GlanceBrief.Price? in
      guard let price = home.prices[symbol], price.price > 0 else { return nil }
      return GlanceBrief.Price(symbol: symbol, usd: price.price, change: price.change)
    }
    return GlanceBrief(
      at: now,
      stories: home.top.isEmpty ? old?.stories ?? [] : home.top.prefix(12).map {
        GlanceBrief.Story(id: $0.id, title: $0.title, lead: String($0.lead.prefix(300)), outlets: $0.outlets, sources: $0.sources, lastSeen: $0.lastSeen)
      },
      prices: prices.isEmpty ? old?.prices ?? [] : prices,
      weather: line.isEmpty ? old?.weather ?? "" : line,
      weatherAt: line.isEmpty ? old?.weatherAt ?? 0 : now
    )
  }

  /// "13° partly cloudy · Neu-Ulm · today 17/9 showers 40%"
  static func weatherLine(_ weather: HomeWeather) -> String {
    guard let forecast = weather.forecast, let now = forecast.now else { return "" }
    func word(_ code: Int) -> String { WeatherWords.word(code).isEmpty ? "" : " " + WeatherWords.word(code) }
    var parts = ["\(Int(now.tempC.rounded()))°" + word(now.code)]
    if let place = forecast.place?.name, !place.isEmpty { parts.append(place) }
    if let day = forecast.days?.first {
      parts.append("today \(Int(day.maxC.rounded()))/\(Int(day.minC.rounded()))" + word(day.code) + (day.rainPct >= 30 ? " \(day.rainPct)%" : ""))
    }
    return parts.joined(separator: " · ")
  }

  /// On a background wake: the news and the prices, and the country if the trail has moved since.
  static func refresh(client: @MainActor () throws -> any BoxRequesting, moved: TrailPoint?) async {
    guard UserDefaults.standard.bool(forKey: placedKey), let box = try? client() else { return }
    if let moved, let code = await box.countryAt(latitude: moved.lat, longitude: moved.lon) {
      GlanceStore.defaults.set(code, forKey: "phrases.last-country")
    }
    let home: HomeSnapshot? = try? await box.getJSON("/v1/home")
    if let home { GlanceStore.keep(brief(home, nil, after: GlanceStore.brief(), now: Int64(Date().timeIntervalSince1970))) }
    redraw()
  }

  /// The box is being forgotten: what it said goes, and the country it named.
  static func forget() {
    GlanceStore.forget()
    PhrasesModel.forgetPlace(in: GlanceStore.defaults)
    UserDefaults.standard.removeObject(forKey: placedKey)
    redraw()
  }
}

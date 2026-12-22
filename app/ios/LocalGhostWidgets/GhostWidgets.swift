import AppIntents
import SwiftUI
import WidgetKit

// THE WIDGET AND THE LOCK-SCREEN CARD. One widget in the sizes both take: small and medium on the
// Home Screen (and in StandBy), the wide card and the line above the clock on the Lock Screen. It
// draws what PhraseGlance.swift works out, half a day ahead, and asks no network for anything.

@main
struct GhostWidgets: WidgetBundle {
  var body: some Widget { GlanceWidget() }
}

struct GlanceWidget: Widget {
  var body: some WidgetConfiguration {
    AppIntentConfiguration(kind: "ai.localghost.glance", intent: GlanceSettings.self, provider: GlanceProvider()) { entry in
      GlanceView(entry: entry)
    }
    .configurationDisplayName("LocalGhost")
    .description("Away, the phrase you are likely to need. At home, the news your box picked and the prices.")
    .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
  }
}

enum ShowsOption: String, AppEnum {
  case automatic, phrases, news

  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Shows"
  static let caseDisplayRepresentations: [ShowsOption: DisplayRepresentation] = [
    .automatic: "Phrases away, news at home", .phrases: "Always phrases", .news: "Always news and prices",
  ]
}

enum TintOption: String, AppEnum {
  case phosphor, white, amber, ice

  static let typeDisplayRepresentation: TypeDisplayRepresentation = "Tint"
  static let caseDisplayRepresentations: [TintOption: DisplayRepresentation] = [
    .phosphor: "Phosphor", .white: "White", .amber: "Amber", .ice: "Ice",
  ]

  var colour: Color {
    switch self {
    case .phosphor: Color(red: 51 / 255, green: 1, blue: 0)
    case .white: Color(white: 0.92)
    case .amber: Color(red: 1, green: 176 / 255, blue: 0)
    case .ice: Color(red: 127 / 255, green: 216 / 255, blue: 1)
    }
  }
}

struct GlanceSettings: WidgetConfigurationIntent {
  static let title: LocalizedStringResource = "LocalGhost"
  static let description = IntentDescription("What the widget shows, and how.")

  @Parameter(title: "Shows", default: .automatic) var shows: ShowsOption
  @Parameter(title: "How to say it", default: true) var sayIt: Bool
  @Parameter(title: "What it means", default: true) var meaning: Bool
  @Parameter(title: "Buttons", default: true) var buttons: Bool
  @Parameter(title: "Tint", default: .phosphor) var tint: TintOption
}

struct GlanceEntry: TimelineEntry {
  let date: Date
  let glance: Glance
  let settings: GlanceSettings
}

struct GlanceProvider: AppIntentTimelineProvider {
  func placeholder(in _: Context) -> GlanceEntry { entry(GlanceSettings()) }
  func snapshot(for settings: GlanceSettings, in _: Context) async -> GlanceEntry { entry(settings) }

  func timeline(for settings: GlanceSettings, in _: Context) async -> Timeline<GlanceEntry> {
    let shows = GlanceShows(rawValue: settings.shows.rawValue) ?? .automatic
    let cards = Glance.timeline(from: Date(), shows, packs: PhrasePack.bundled(), brief: GlanceStore.brief(), GlanceStore.defaults)
    return Timeline(entries: cards.map { GlanceEntry(date: $0.date, glance: $0.glance, settings: settings) }, policy: .atEnd)
  }

  private func entry(_ settings: GlanceSettings) -> GlanceEntry {
    let shows = GlanceShows(rawValue: settings.shows.rawValue) ?? .automatic
    return GlanceEntry(
      date: Date(), glance: Glance(at: Date(), shows, packs: PhrasePack.bundled(), brief: GlanceStore.brief(), GlanceStore.defaults),
      settings: settings
    )
  }
}

struct GlanceView: View {
  @Environment(\.widgetFamily) private var family
  let entry: GlanceEntry

  var body: some View {
    GlanceCard(glance: entry.glance, settings: entry.settings, family: family)
      .widgetURL(entry.glance.link)
      .containerBackground(for: .widget) { Color(red: 17 / 255, green: 17 / 255, blue: 17 / 255) }
  }
}

struct GlanceCard: View {
  let glance: Glance
  let settings: GlanceSettings
  let family: WidgetFamily

  private var accent: Color { settings.tint.colour }
  private let dim = Color(white: 0.63)

  @ViewBuilder
  var body: some View {
    switch family {
    case .accessoryInline: Text(inline)
    case .accessoryRectangular: card
    default: home
    }
  }

  private func mono(_ text: String, _ style: Font.TextStyle, _ colour: Color, lines: Int = 1) -> some View {
    Text(text).font(.system(style, design: .monospaced)).foregroundStyle(colour).lineLimit(lines).minimumScaleFactor(0.75)
  }

  private var shortPrices: String { glance.prices.map(\.short).joined(separator: "  ") }

  // MARK: The Lock Screen

  private var inline: String {
    switch glance.card {
    case .phrase(let words): "\(words.local) · \(words.en)"
    case .news(let story): glance.prices.isEmpty ? story?.title ?? "" : shortPrices
    case .nothing: "LocalGhost"
    }
  }

  private var card: some View {
    VStack(alignment: .leading, spacing: 1) {
      switch glance.card {
      case .phrase(let words):
        Text(words.local).font(.headline).lineLimit(1).minimumScaleFactor(0.6).widgetAccentable()
        if settings.sayIt { mono(words.sayIt, .caption, .primary) }
        if settings.meaning { Text(words.en).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
      case .news(let story):
        if !glance.prices.isEmpty { mono(shortPrices, .caption, .primary).widgetAccentable() }
        if let story { Text(story.title).font(.caption).lineLimit(glance.prices.isEmpty ? 3 : 2) }
      case .nothing(let why):
        Text(why).font(.caption).lineLimit(3)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
  }

  // MARK: The Home Screen

  private var wide: Bool { family == .systemMedium }

  private var home: some View {
    VStack(alignment: .leading, spacing: 4) {
      switch glance.card {
      case .phrase(let words):
        mono(words.head, .caption2, dim)
        Spacer(minLength: 0)
        Text(words.local).font(wide ? .title2 : .headline).foregroundStyle(.white).lineLimit(wide ? 2 : 3).minimumScaleFactor(0.6).widgetAccentable()
        if settings.sayIt { mono(words.sayIt, .caption, accent, lines: 2) }
        if settings.meaning { Text(words.en).font(.caption).foregroundStyle(dim).lineLimit(wide ? 1 : 2) }
        Spacer(minLength: 0)
        if settings.buttons {
          HStack(spacing: 14) {
            button("say", SayPhraseIntent(words: words.local, voice: words.voice))
            button("next", NextCardIntent(news: false))
            if wide { button("got it", GotItIntent(phrase: words.id, language: words.lang)) }
          }
        }
      case .news(let story):
        news(story)
      case .nothing(let why):
        mono("LocalGhost", .caption2, accent)
        Spacer(minLength: 0)
        Text(why).font(.caption).foregroundStyle(dim)
        Spacer(minLength: 0)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
  }

  @ViewBuilder
  private func news(_ story: GlanceBrief.Story?) -> some View {
    if wide {
      mono(glance.prices.map(\.line).joined(separator: " · "), .caption, accent).widgetAccentable()
      // where the person is, in effect: hidden while the iPhone is locked
      if !glance.weather.isEmpty { mono(glance.weather, .caption2, dim).privacySensitive() }
    } else {
      ForEach(glance.prices, id: \.symbol) { mono($0.line, .caption, accent).widgetAccentable() }
    }
    Spacer(minLength: 0)
    if let story {
      Text(story.title).font(wide ? .subheadline : .caption).foregroundStyle(.white).lineLimit(wide ? 3 : 4).minimumScaleFactor(0.85)
      if wide, !story.outlets.isEmpty { Text(story.outlets.prefix(3).joined(separator: " · ")).font(.caption2).foregroundStyle(dim).lineLimit(1) }
    }
    Spacer(minLength: 0)
    HStack {
      mono(glance.asOf, .caption2, dim)
      Spacer()
      if settings.buttons, story != nil { button("next", NextCardIntent(news: true)) }
    }
  }

  private func button(_ title: String, _ intent: some AppIntent) -> some View {
    Button(intent: intent) { mono("[ \(title) ]", .caption, accent).fixedSize().padding(.vertical, 4).contentShape(Rectangle()) }
      .buttonStyle(.plain)
      .accessibilityLabel(title)
  }
}

import SwiftUI

/// A small line of closes, rising in the accent and falling in the warning colour.
struct PriceLine: View {
  @Environment(GhostTheme.self) private var theme
  let values: [Double]

  var body: some View {
    GeometryReader { proxy in
      if values.count >= 2, let low = values.min(), let high = values.max() {
        let span = max(high - low, high * 0.000_1, .leastNonzeroMagnitude)
        Path { path in
          for (index, value) in values.enumerated() {
            let x = proxy.size.width * CGFloat(index) / CGFloat(values.count - 1)
            let y = proxy.size.height * (1 - CGFloat((value - low) / span))
            if index == 0 { path.move(to: CGPoint(x: x, y: y)) } else { path.addLine(to: CGPoint(x: x, y: y)) }
          }
        }
        .stroke((values.last ?? 0) >= (values.first ?? 0) ? theme.accent : theme.warning, lineWidth: 1.2)
      }
    }
    .accessibilityHidden(true)
  }
}

/// CRYPTO: the rank list's first hundred, the box's prices, each coin's week as a line.
struct CryptoView: View {
  @Environment(GhostTheme.self) private var theme
  let model: CryptoModel
  let onOpenCoin: (String) -> Void

  var body: some View {
    GhostScreen {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          TerminalSectionLabel(text: "Crypto prices")
            .padding(.bottom, 6)
          switch model.load {
          case .loading:
            BoxAsking()
          case .failed(let why):
            GhostErrorBanner(message: why)
          case .loaded:
            if !model.marketLine.isEmpty {
              Text(model.marketLine)
                .font(theme.font(.caption))
                .foregroundStyle(theme.textDim)
                .padding(.bottom, 8)
            }
            if model.rows.isEmpty {
              Text("No rank list on the box yet: Coinbase's is fetched hourly.")
                .font(theme.font(.callout))
                .foregroundStyle(theme.textDim)
            }
            ForEach(model.rows) { row in
              Button { onOpenCoin(row.symbol) } label: { coinRow(row) }
                .buttonStyle(.plain)
            }
          }
        }
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      .refreshable { await model.refresh() }
    }
    .task {
      await model.refresh()
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(5))
        guard !Task.isCancelled else { return }
        await model.tick()
      }
    }
  }

  private func coinRow(_ row: CryptoRow) -> some View {
    HStack(spacing: 10) {
      Text("\(row.rank)")
        .font(theme.font(.caption))
        .foregroundStyle(theme.textDim)
        .frame(width: 28, alignment: .trailing)
      VStack(alignment: .leading, spacing: 2) {
        Text(row.symbol).font(theme.font(.body, weight: .semibold)).foregroundStyle(theme.accent)
        Text(row.name).font(theme.font(.caption)).foregroundStyle(theme.textDim).lineLimit(1)
      }
      .frame(width: 96, alignment: .leading)
      PriceLine(values: model.sparks[row.symbol] ?? [])
        .frame(height: 24)
      VStack(alignment: .trailing, spacing: 2) {
        Text(MarketWords.money(row.price)).font(theme.font(.callout)).foregroundStyle(theme.text)
        Text(MarketWords.change(row.change))
          .font(theme.font(.caption))
          .foregroundStyle((row.change ?? 0) < 0 ? theme.warning : theme.accent)
      }
      .frame(width: 92, alignment: .trailing)
    }
    .padding(.vertical, 9)
    .overlay(alignment: .bottom) { Rectangle().fill(theme.border).frame(height: 0.5) }
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }
}

/// One coin: its price, its line over a day, a week or a month, what it is, and the markets the
/// box blended its price from.
struct CoinView: View {
  @Environment(GhostTheme.self) private var theme
  @Environment(\.openURL) private var openURL
  let model: CoinModel

  var body: some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          switch model.load {
          case .loading:
            BoxAsking()
          case .failed(let why):
            GhostErrorBanner(message: why)
          case .loaded:
            if let page = model.page { contents(page) }
          }
        }
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      .refreshable { await model.refresh() }
    }
    .task { await model.refresh() }
  }

  @ViewBuilder
  private func contents(_ page: CoinPage) -> some View {
    HStack(alignment: .firstTextBaseline) {
      Text(model.symbol).font(theme.font(.title2, weight: .bold)).foregroundStyle(theme.accent)
      Text(page.name).font(theme.font(.body)).foregroundStyle(theme.textDim)
      Spacer()
      if page.rank > 0 {
        Text("#\(page.rank)").font(theme.font(.caption)).foregroundStyle(theme.textDim)
      }
    }
    HStack(alignment: .lastTextBaseline) {
      Text("$" + MarketWords.money(model.price)).font(theme.font(.title)).foregroundStyle(theme.text)
      Text(MarketWords.change(model.change))
        .font(theme.font(.callout))
        .foregroundStyle((model.change ?? 0) < 0 ? theme.warning : theme.accent)
    }

    Picker("Range", selection: Binding(get: { model.range }, set: { value in Task { await model.show(value) } })) {
      ForEach(PriceRange.allCases, id: \.self) { range in
        Text(range.rawValue).tag(range)
      }
    }
    .pickerStyle(.segmented)

    PriceLine(values: model.points.map(\.c))
      .frame(height: 140)
    if let moved = model.rangeChange {
      Text("\(MarketWords.change(moved)) over \(model.range.rawValue)")
        .font(theme.font(.caption))
        .foregroundStyle(theme.textDim)
    }

    VStack(alignment: .leading, spacing: 4) {
      if page.marketCap > 0 { fact("market cap", "$" + MarketWords.big(page.marketCap)) }
      if page.volume24 > 0 { fact("24 h volume", "$" + MarketWords.big(page.volume24)) }
      if page.supply > 0 { fact("supply", MarketWords.big(page.supply)) }
    }

    let about = page.written.isEmpty ? page.description : page.written
    if !about.isEmpty {
      TerminalSectionLabel(text: "What it is")
      Text(about).font(theme.font(.callout)).foregroundStyle(theme.text)
      if !page.written.isEmpty, !page.writtenFrom.isEmpty {
        Text("written by the box from \(page.writtenFrom)")
          .font(theme.font(.caption))
          .foregroundStyle(theme.textDim)
      }
    }
    if let site = validatedChatSourceURL(page.website) {
      Button(site.host ?? page.website) { openURL(site) }
        .font(theme.font(.caption))
        .foregroundStyle(theme.accent)
    }

    if !page.markets.isEmpty {
      TerminalSectionLabel(text: "Where the price comes from")
      ForEach(page.markets) { market in
        HStack {
          Text("\(market.exchange) \(market.quote)")
            .foregroundStyle(market.out.isEmpty ? theme.text : theme.textDim)
          Spacer()
          Text(market.out.isEmpty
            ? "\(MarketWords.money(market.usd)) · \(Int((market.weight * 100).rounded()))%"
            : "left out: \(market.out)")
            .foregroundStyle(market.out.isEmpty ? theme.textDim : theme.warning)
        }
        .font(theme.font(.caption))
      }
    }
  }

  private func fact(_ label: String, _ value: String) -> some View {
    HStack {
      Text(label).foregroundStyle(theme.textDim)
      Spacer()
      Text(value).foregroundStyle(theme.text)
    }
    .font(theme.font(.callout))
  }
}

/// NEWS: the box's stories, most reported first. A tap shows the outlets' headlines; a headline
/// opens in the browser (http and https only).
struct NewsView: View {
  @Environment(GhostTheme.self) private var theme
  @Environment(\.openURL) private var openURL
  let model: NewsModel
  var focus: Int64?

  var body: some View {
    GhostScreen {
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 12) {
            TerminalSectionLabel(text: "News")
            if let brief = model.news?.brief, !brief.isEmpty {
              Text(brief)
                .font(theme.font(.callout))
                .foregroundStyle(theme.text)
                .padding(14)
                .background(theme.surface)
                .overlay { Rectangle().stroke(theme.accentDim, lineWidth: 1) }
            }
            switch model.load {
            case .loading:
              BoxAsking()
            case .failed(let why):
              GhostErrorBanner(message: why)
            case .loaded:
              if model.stories.isEmpty {
                Text("No stories on the box yet.")
                  .font(theme.font(.callout))
                  .foregroundStyle(theme.textDim)
              }
              ForEach(model.stories) { story in
                storyRow(story).id(story.id)
              }
            }
          }
          .padding(20)
          .frame(maxWidth: 700, alignment: .leading)
          .frame(maxWidth: .infinity)
        }
        .refreshable { await model.refresh() }
        .task {
          if let focus { model.focus(focus) }
          await model.refresh()
          if let focus { proxy.scrollTo(focus, anchor: .top) }
        }
      }
    }
  }

  private func storyRow(_ story: HomeNewsStory) -> some View {
    let open = model.expanded == story.id
    return VStack(alignment: .leading, spacing: 6) {
      Button { model.toggle(story.id) } label: {
        VStack(alignment: .leading, spacing: 4) {
          Text(story.title)
            .font(theme.font(.body, weight: .semibold))
            .foregroundStyle(theme.text)
            .multilineTextAlignment(.leading)
          Text(open ? story.summary : story.lead)
            .font(theme.font(.callout))
            .foregroundStyle(theme.textDim)
            .multilineTextAlignment(.leading)
          Text("\(story.sources) source\(story.sources == 1 ? "" : "s")")
            .font(theme.font(.caption))
            .foregroundStyle(theme.accentDim)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      if open {
        ForEach(Array(story.items.enumerated()), id: \.offset) { _, item in
          Button {
            if let url = validatedChatSourceURL(item.link) { openURL(url) }
          } label: {
            VStack(alignment: .leading, spacing: 2) {
              Text(item.outlet).font(theme.font(.caption)).foregroundStyle(theme.accent)
              Text(item.title).font(theme.font(.callout)).foregroundStyle(theme.text)
                .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .buttonStyle(.plain)
          .disabled(validatedChatSourceURL(item.link) == nil)
        }
      }
    }
    .padding(14)
    .background(theme.surface)
    .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
  }
}

/// WEATHER: Home's forecast for where the iPhone is, in full: now, the next day hour by hour,
/// the days ahead.
struct WeatherDetailView: View {
  @Environment(GhostTheme.self) private var theme
  let weather: HomeWeather?

  var body: some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          TerminalSectionLabel(text: "Weather")
          if let forecast = weather?.forecast {
            if let place = forecast.place {
              Text([place.name, place.country].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", "))
                .font(theme.font(.callout))
                .foregroundStyle(theme.textDim)
            }
            if let now = forecast.now {
              Text("\(Int(now.tempC.rounded()))° \(WeatherWords.word(now.code))")
                .font(theme.font(.title, weight: .semibold))
                .foregroundStyle(theme.text)
              Text([
                now.feelsC.map { "feels \(Int($0.rounded()))°" },
                "wind \(Int(now.windKmh.rounded())) km/h",
                now.humidity.map { "humidity \($0)%" },
              ].compactMap { $0 }.joined(separator: " · "))
                .font(theme.font(.caption))
                .foregroundStyle(theme.textDim)
            }
            let hours = Array((forecast.hours ?? []).prefix(24))
            if !hours.isEmpty {
              TerminalSectionLabel(text: "Hour by hour").padding(.top, 8)
              PriceLine(values: hours.map(\.tempC)).frame(height: 60)
              ForEach(hours) { hour in
                HStack {
                  Text(String(hour.at.suffix(5))).foregroundStyle(theme.textDim).frame(width: 56, alignment: .leading)
                  Text("\(Int(hour.tempC.rounded()))°").foregroundStyle(theme.text).frame(width: 44, alignment: .leading)
                  Text(WeatherWords.word(hour.code)).foregroundStyle(theme.textDim)
                  Spacer()
                  if let rain = hour.rainPct, rain > 0 {
                    Text("\(rain)%").foregroundStyle(theme.accentDim)
                  }
                }
                .font(theme.font(.caption))
              }
            }
            if let days = forecast.days, !days.isEmpty {
              TerminalSectionLabel(text: "The days ahead").padding(.top, 8)
              ForEach(days) { day in
                HStack {
                  Text(WeatherWords.day(day.date)).foregroundStyle(theme.textDim).frame(width: 56, alignment: .leading)
                  Text("\(Int(day.maxC.rounded()))° / \(Int(day.minC.rounded()))°").foregroundStyle(theme.text)
                    .frame(width: 90, alignment: .leading)
                  Text(WeatherWords.word(day.code)).foregroundStyle(theme.textDim)
                  Spacer()
                  if day.rainPct > 0 { Text("\(day.rainPct)%").foregroundStyle(theme.accentDim) }
                }
                .font(theme.font(.callout))
              }
            }
          } else {
            Text(weather?.text?.isEmpty == false
              ? weather!.text!
              : "No forecast yet. Home asks the box for one once this iPhone has a position.")
              .font(theme.font(.callout))
              .foregroundStyle(theme.textDim)
          }
        }
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
    }
  }
}

nonisolated enum WeatherWords {
  /// WMO weather codes, as Home's card says them.
  static func word(_ code: Int) -> String {
    switch code {
    case 0: "clear"
    case 1: "mostly clear"
    case 2: "partly cloudy"
    case 3: "overcast"
    case 45, 48: "fog"
    case 51, 53, 55: "drizzle"
    case 56, 57: "freezing drizzle"
    case 61, 63, 65: "rain"
    case 66, 67: "freezing rain"
    case 71, 73, 75, 77: "snow"
    case 80, 81, 82: "showers"
    case 85, 86: "snow showers"
    case 95, 96, 99: "thunderstorm"
    default: ""
    }
  }

  /// "2026-12-20" to "Sun".
  static func day(_ date: String) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_GB")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = TimeZone(identifier: "UTC")
    formatter.dateFormat = "yyyy-MM-dd"
    guard let parsed = formatter.date(from: date) else { return String(date.suffix(5)) }
    formatter.dateFormat = "EEE"
    return formatter.string(from: parsed)
  }
}

/// A coin's page with its own model, made once for the coin it is opened on.
struct CoinScreen: View {
  @State private var model: CoinModel

  init(symbol: String, client: @escaping @MainActor () throws -> any BoxRequesting) {
    _model = State(initialValue: CoinModel(symbol: symbol, client: client))
  }

  var body: some View {
    CoinView(model: model)
  }
}

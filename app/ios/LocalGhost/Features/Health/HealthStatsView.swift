import SwiftUI

/// HEALTH, three pages deep: every kind the box holds as a tile, one kind's window in full, one
/// day's numbers and its heart rate. Stats, not judgements.
struct HealthStatsView: View {
  @Environment(GhostTheme.self) private var theme
  @State private var model: HealthStatsModel
  @State private var weekOpen = false
  private let onOpenDay: (String) -> Void
  private let onSync: () -> Void

  init(
    client: @escaping @MainActor () throws -> any BoxRequesting,
    onOpenDay: @escaping (String) -> Void, onSync: @escaping () -> Void
  ) {
    _model = State(initialValue: HealthStatsModel(client: client))
    self.onOpenDay = onOpenDay
    self.onSync = onSync
  }

  var body: some View {
    GhostScreen {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          if let day = model.day {
            dayPage(day)
          } else if let metric = model.metric {
            kindPage(metric)
          } else {
            dashboard
          }
        }
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      .id("\(model.metric ?? "")|\(model.day ?? "")") // each page opens at its top
      .refreshable { await model.refresh() }
    }
    .task { await model.refresh() }
  }

  // MARK: The dashboard

  @ViewBuilder
  private var dashboard: some View {
    TerminalSectionLabel(text: "Health")
    small("your box's copy, from the phones that send it · a tile opens the kind, a day opens the day")
    if let newest = model.days.last { small("the box holds days up to \(newest)") }
    switch model.load {
    case .loading: BoxAsking()
    case .failed(let why): GhostErrorBanner(message: why)
    case .loaded:
      if model.series.isEmpty {
        small("No health data on the box yet. Send it from SYNC › Health.")
        GhostButton(title: "Open sync", action: onSync)
      } else {
        windowChips
        let days = model.windowDays
        small(HealthText.windowLine(days, kinds: model.series.filter { !model.cut($0).isEmpty }.count))
        if let newest = days.last {
          Button("> newest day \(newest) ›") { Task { await model.open(day: newest) } }
            .font(theme.font(.callout))
            .foregroundStyle(theme.accent)
        }
        week
        ForEach(HealthText.groups, id: \.self) { group in
          let tiles = model.series.filter { HealthText.kind($0.metric).group == group && !model.cut($0).isEmpty }
          if !tiles.isEmpty {
            TerminalSectionLabel(text: group).padding(.top, 4)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
              ForEach(tiles) { tile($0) }
            }
          }
        }
      }
    }
  }

  private var windowChips: some View {
    HStack(spacing: 8) {
      ForEach(HealthText.Window.allCases) { window in
        let on = model.window == window
        Button(window.chip) { model.window = window }
          .font(theme.font(.caption))
          .foregroundStyle(on ? theme.background : theme.accent)
          .padding(.horizontal, 10)
          .padding(.vertical, 7)
          .background(on ? theme.accent : theme.background)
          .overlay { Rectangle().stroke(theme.accent, lineWidth: 1) }
          .accessibilityAddTraits(on ? .isSelected : [])
      }
    }
  }

  @ViewBuilder
  private var week: some View {
    let weeks = model.weeks
    if !weeks.isEmpty {
      TerminalSectionLabel(text: "This week")
      small(HealthText.glance(weeks))
      Button(weekOpen ? "[ − against last week ]" : "[ + against last week ]") { weekOpen.toggle() }
        .font(theme.font(.caption))
        .foregroundStyle(theme.accent)
      if weekOpen {
        ForEach(weeks, id: \.label) { week in
          Text("\(week.label) \(week.line)").font(theme.font(.caption))
        }
      }
    }
  }

  @ViewBuilder
  private func tile(_ series: HealthSeries) -> some View {
    let points = model.cut(series)
    if let summary = HealthText.summary(points) {
      Button { model.metric = series.metric } label: {
        VStack(alignment: .leading, spacing: 3) {
          Text(HealthText.label(series.metric)).font(theme.font(.caption)).foregroundStyle(theme.textDim)
          Text(HealthText.format(series.metric, summary.latest)).font(theme.font(.headline))
          Text(HealthText.tileLine(series.metric, summary, today: model.today)).font(theme.font(.caption2)).foregroundStyle(theme.textDim)
          HealthBars(values: points.map(\.value)).frame(height: 28)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
    }
  }

  // MARK: One kind

  @ViewBuilder
  private func kindPage(_ metric: String) -> some View {
    let series = model.series.first { $0.metric == metric }
    let points = series.map(model.cut) ?? []
    back("health")
    TerminalSectionLabel(text: HealthText.label(metric))
    windowChips
    small(HealthText.windowLine(points.map(\.day), kinds: 1))
    if let series, let summary = HealthText.summary(points) {
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Text("> \(HealthText.label(metric))").foregroundStyle(theme.accent)
          Spacer()
          Text(HealthText.format(metric, summary.latest)).font(theme.font(.headline))
        }
        HealthBars(values: points.map(\.value), mean: summary.mean).frame(height: 120)
        HStack {
          Text(points.first?.day ?? "")
          Spacer()
          Text("- - mean \(HealthText.format(metric, summary.mean))")
          Spacer()
          Text(points.last?.day ?? "")
        }
        .font(theme.font(.caption2))
        .foregroundStyle(theme.textDim)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
      }
      .font(theme.font(.callout))
      .padding(12)
      .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }

      TerminalSectionLabel(text: "Stats")
      ForEach(HealthText.statLines(metric, summary, window: model.window.name), id: \.self) {
        Text($0).font(theme.font(.callout))
      }
      ForEach(extraLines(metric, series, points, summary), id: \.self) { small($0) }

      TerminalSectionLabel(text: "By weekday")
      let means = HealthText.weekdayMeans(points)
      columns(means.enumerated().map { (HealthText.weekdayLetters[$0.offset], $0.element) }, metric)
      let line = HealthText.weekdayLine(metric, means)
      if !line.isEmpty { small(line) }

      let months = HealthText.months(series.points)
      if months.count >= 2 {
        TerminalSectionLabel(text: "By month")
        columns(months.map { (String(HealthText.monthShort($0.month).prefix(3)), $0.mean) }, metric)
        small("the mean a day, each month")
      }
      TerminalSectionLabel(text: "Records")
      small(HealthText.records(metric, series.points))

      TerminalSectionLabel(text: "Days")
      ForEach(points.reversed(), id: \.day) { point in
        Button { Task { await model.open(day: point.day) } } label: {
          HStack(spacing: 10) {
            Text(point.day).foregroundStyle(theme.textDim)
            Text(HealthText.format(metric, point.value)).frame(width: 86, alignment: .leading)
            GeometryReader { proxy in
              Rectangle().fill(point.day == summary.latestDay ? theme.accent : theme.accentDim)
                .frame(width: summary.max > 0 ? proxy.size.width * max(0, point.value / summary.max) : 0)
            }
            .frame(height: 8)
            Text("›").foregroundStyle(theme.textDim)
          }
          .font(theme.font(.caption))
          .padding(.vertical, 4)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    } else {
      small("no days of \(HealthText.label(metric)) in this window")
    }
  }

  private func extraLines(
    _ metric: String, _ series: HealthSeries, _ points: [HealthPoint], _ summary: HealthText.Summary
  ) -> [String] {
    var lines = ["\(HealthText.delta(metric, summary.latest - summary.mean)) on the \(model.window.name) mean of \(HealthText.format(metric, summary.mean))"]
    lines.append(HealthText.spread(metric, points))
    lines.append(HealthText.week(metric, series.points, today: model.today)?.line ?? "")
    if model.window.holds(14) { lines.append(HealthText.trend(series.points, today: model.today, days: 7)) }
    if model.window.holds(60) { lines.append(HealthText.trend(series.points, today: model.today, days: 30)) }
    if metric == "sleep_minutes" {
      let awake = model.series.first { $0.metric == "sleep_awake_minutes" }?.points.first { $0.day == summary.latestDay }?.value
      if let share = HealthText.efficiency(total: summary.latest, awake: awake) {
        lines.append("efficiency \(Int(share.rounded()))% on \(summary.latestDay) (asleep over time in bed)")
      }
    }
    return lines.filter { !$0.isEmpty }
  }

  /// Labelled bars side by side, each with its number over it.
  private func columns(_ items: [(label: String, value: Double?)], _ metric: String) -> some View {
    let top = items.compactMap(\.value).max() ?? 0
    return HStack(alignment: .bottom, spacing: 4) {
      ForEach(Array(items.enumerated()), id: \.offset) { index, item in
        VStack(spacing: 2) {
          if let value = item.value {
            Text(HealthText.format(metric, value).split(separator: " ").first.map(String.init) ?? "")
              .foregroundStyle(theme.textDim)
            Rectangle().fill(index == items.count - 1 && items.count != 7 ? theme.accent : theme.accentDim)
              .frame(height: top > 0 ? max(1, 40 * value / top) : 1)
          } else {
            Rectangle().fill(theme.border).frame(height: 1)
          }
          Text(item.label).foregroundStyle(theme.textDim)
        }
        .font(theme.font(.caption2))
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .frame(maxWidth: .infinity)
      }
    }
    .frame(height: 78, alignment: .bottom)
  }

  // MARK: One day

  @ViewBuilder
  private func dayPage(_ day: String) -> some View {
    back("back")
    TerminalSectionLabel(text: day)
    HStack {
      if let previous = model.neighbour(-1) { link("‹ \(previous)") { await model.open(day: previous) } }
      Spacer()
      if let next = model.neighbour(1) { link("\(next) ›") { await model.open(day: next) } }
    }
    if let detail = model.detail {
      let metrics = detail.metrics ?? [:]
      if metrics.isEmpty { small("nothing recorded for the day") }
      ForEach(HealthText.groups, id: \.self) { group in
        let keys = metrics.keys.filter { $0 != "calories" && HealthText.kind($0).group == group }
          .sorted { HealthText.order($0) < HealthText.order($1) }
        if !keys.isEmpty {
          TerminalSectionLabel(text: group)
          ForEach(keys, id: \.self) { key in
            Text(HealthText.dayLine(key, metrics[key] ?? 0, mean: model.mean30(key))).font(theme.font(.callout))
          }
          if group == "SLEEP",
             let share = HealthText.efficiency(total: metrics["sleep_minutes"] ?? 0, awake: metrics["sleep_awake_minutes"]) {
            small("efficiency \(Int(share.rounded()))% (asleep over time in bed)")
          }
        }
      }
      let samples = detail.samples ?? []
      TerminalSectionLabel(text: "Heart rate through the day")
      small(HealthText.samplesLine(samples) {
        Date(timeIntervalSince1970: TimeInterval($0)).formatted(date: .omitted, time: .shortened)
      })
      if !samples.isEmpty {
        HeartCurve(samples: samples, start: DayWords.bounds(day).from)
          .frame(height: 110)
          .padding(6)
          .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
        HStack {
          ForEach(["00", "06", "12", "18", "24"], id: \.self) { hour in
            Text(hour)
            if hour != "24" { Spacer() }
          }
        }
        .font(theme.font(.caption2))
        .foregroundStyle(theme.textDim)
      }
      GhostButton(title: "Open the day") { onOpenDay(day) }
      small("the day's own page: its photos, places, notes and check-in")
    } else if model.detailFailed {
      GhostErrorBanner(message: "The box did not answer: is it unlocked?")
    } else {
      BoxAsking()
    }
  }

  // MARK: Pieces

  private func back(_ label: String) -> some View {
    Button("‹ \(label)") { model.back() }.font(theme.font(.caption)).foregroundStyle(theme.accent)
  }

  private func link(_ label: String, action: @escaping () async -> Void) -> some View {
    Button(label) { Task { await action() } }.font(theme.font(.caption)).foregroundStyle(theme.accent)
  }

  private func small(_ text: String) -> some View {
    Text(text).font(theme.font(.caption)).foregroundStyle(theme.textDim)
  }
}

/// Bars from zero, scaled to the window's own highest, the latest lit; the mean as a dashed line.
struct HealthBars: View {
  @Environment(GhostTheme.self) private var theme
  let values: [Double]
  var mean: Double?

  var body: some View {
    Canvas { context, size in
      guard let high = values.max(), !values.isEmpty else { return }
      let top = high > 0 ? high : 1
      let step = size.width / CGFloat(values.count)
      for (index, value) in values.enumerated() {
        let height = CGFloat(max(0, value) / top) * size.height
        let bar = CGRect(x: CGFloat(index) * step + step * 0.15, y: size.height - height, width: max(step * 0.7, 1), height: height)
        context.fill(Path(bar), with: .color(index == values.count - 1 ? theme.accent : theme.accentDim))
      }
      if let mean, mean > 0 {
        let y = size.height - CGFloat(mean / top) * size.height
        var line = Path()
        line.move(to: CGPoint(x: 0, y: y))
        line.addLine(to: CGPoint(x: size.width, y: y))
        context.stroke(line, with: .color(theme.textDim), style: StrokeStyle(lineWidth: 1, dash: [6, 6]))
      }
    }
    .accessibilityHidden(true)
  }
}

/// The five-minute readings over the day's 24 hours. A gap of more than half an hour stays a gap.
struct HeartCurve: View {
  @Environment(GhostTheme.self) private var theme
  let samples: [HeartSample]
  let start: Int64

  var body: some View {
    Canvas { context, size in
      guard let low = samples.map(\.bpm).min(), let high = samples.map(\.bpm).max() else { return }
      let span = high > low ? high - low : 1
      let point = { (sample: HeartSample) in
        CGPoint(
          x: min(1, max(0, CGFloat(sample.at - start) / 86400)) * size.width,
          y: size.height - CGFloat((sample.bpm - low) / span) * size.height
        )
      }
      for y in [0, size.height] {
        var guide = Path()
        guide.move(to: CGPoint(x: 0, y: y))
        guide.addLine(to: CGPoint(x: size.width, y: y))
        context.stroke(guide, with: .color(theme.border), style: StrokeStyle(lineWidth: 1, dash: [4, 6]))
      }
      var curve = Path()
      var last: HeartSample?
      for sample in samples {
        let at = point(sample)
        if let last, sample.at - last.at <= 1800 {
          curve.addLine(to: at)
        } else {
          context.fill(Path(CGRect(x: at.x - 1, y: at.y - 1, width: 2, height: 2)), with: .color(theme.accent))
          curve.move(to: at)
        }
        last = sample
      }
      context.stroke(curve, with: .color(theme.accent), lineWidth: 1.5)
    }
    .accessibilityHidden(true)
  }
}

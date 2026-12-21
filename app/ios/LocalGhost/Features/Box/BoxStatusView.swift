import SwiftUI

/// BOX STATUS: every daemon, the machine under them and the datastores, asked again while the
/// screen is open. A tap opens one's own rows and its history; the archive's progress is folded
/// under ghost.framed, the data feeds under ghost.tallyd.
struct BoxStatusView: View {
  @Environment(GhostTheme.self) private var theme
  @State private var confirmingForget = false
  @State private var detail: BoxDetailModel
  @State private var folds: Set<String> = []
  @State private var showAll = false

  let model: BoxModel
  let onForgotten: () -> Void

  init(
    model: BoxModel, client: @escaping @MainActor () throws -> any BoxRequesting, onForgotten: @escaping () -> Void
  ) {
    self.model = model
    self.onForgotten = onForgotten
    _detail = State(initialValue: BoxDetailModel(client: client))
  }

  private var now: Int64 { Int64(Date().timeIntervalSince1970) }

  var body: some View {
    GhostScreen {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          if let name = detail.name { daemonPage(name) } else { fleet }
        }
        .foregroundStyle(theme.text)
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      .id(detail.name ?? "fleet")
      .refreshable { await refresh() }
    }
    .task {
      await detail.refresh()
      var beats = 0
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(10))
        guard !Task.isCancelled else { return }
        beats += 1
        await model.refresh()
        if beats % 3 == 0 { await detail.refresh() }
      }
    }
    .confirmationDialog("Forget this box?", isPresented: $confirmingForget, titleVisibility: .visible) {
      Button("Forget this box", role: .destructive) {
        Task {
          // the model says why when it fails, and what to do next (its errorMessage, shown below)
          guard (try? await model.forget()) != nil else { return }
          onForgotten()
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(BoxView.forgetWords)
    }
  }

  private func refresh() async {
    await model.refresh()
    await detail.refresh()
  }

  private func small(_ words: String, _ colour: Color? = nil) -> some View {
    Text(words).font(theme.font(.caption)).foregroundStyle(colour ?? theme.textDim)
  }

  private func colour(_ tone: BoxStatusText.Tone) -> Color {
    switch tone {
    case .good: theme.accent
    case .quiet: theme.textDim
    case .warn, .bad: theme.warning
    }
  }

  // MARK: The fleet

  @ViewBuilder
  private var fleet: some View {
    TerminalSectionLabel(text: "Box status")
    small("The processes running on your box. This app asks them how they are; it does not run them.")
    if let fresh = detail.freshness, fresh.stale {
      small("⚠ STALE, last sample \(fresh.age >= 0 ? BoxStatusText.age(fresh.age) + " ago" : "never"). "
        + "The watcher itself may be down: what is below is the last known state, not the present.", theme.warning)
    }
    if let status = model.status {
      let rows = BoxStatusText.rows(status)
      ForEach(rows) { row in
        VStack(alignment: .leading, spacing: 0) {
          Button { showAll = false; Task { await detail.open(row) } } label: { rowLabel(row) }
            .buttonStyle(.plain)
          if row.id == "ghost.framed" { pipelineFold }
          if row.id == "ghost.tallyd" { feedsFold }
        }
        .padding(12)
        .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
      }
      if !rows.contains(where: { $0.id == "ghost.framed" }) { pipelineFold }
      if !rows.contains(where: { $0.id == "ghost.tallyd" }) { feedsFold }
    } else {
      BoxAsking()
    }

    if let message = model.errorMessage {
      GhostErrorBanner(message: message).accessibilityIdentifier("box.error")
    }
    if let note = model.keyNote { small("> \(note)", theme.accentDim) }
    GhostButton(title: "Refresh") { Task { await refresh() } }
      .accessibilityIdentifier("box.refresh")
      .padding(.top, 8)
    GhostButton(title: "Forget this box") { confirmingForget = true }
      .accessibilityIdentifier("box.forget")
      .padding(.top, 8)
  }

  private func rowLabel(_ row: BoxStatusRow) -> some View {
    let colour = row.state == .working ? theme.accent : row.state == .idle ? theme.textDim : theme.warning
    return VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .firstTextBaseline) {
        Text("\(row.mark) \(row.id)").foregroundStyle(row.state == .error ? theme.warning : theme.accent)
        Spacer()
        Text(row.word).font(theme.font(.caption)).foregroundStyle(colour)
      }
      .font(theme.font(.callout))
      Text(row.role).font(theme.font(.caption))
      small(row.detail)
    }
    .multilineTextAlignment(.leading)
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
  }

  private func fold(_ key: String, _ line: String, @ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Button {
        if folds.contains(key) { folds.remove(key) } else { folds.insert(key) }
      } label: {
        HStack { small(line); Spacer(); small(folds.contains(key) ? "▾" : "▸") }
          .frame(minHeight: 34)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      if folds.contains(key) { content() }
    }
    .padding(.top, 6)
  }

  // MARK: The archive

  private var pipelineFold: some View {
    fold("pipeline", BoxStatusText.pipelineLine(detail.pipeline, missing: detail.pipelineMissing)) {
      if let p = detail.pipeline, p.total > 0 {
        Text("\(p.photos) photos · \(p.videos) videos").font(theme.font(.callout))
        stage("at the latest stage (v\(p.version))", p.atLatest, height: 8)
        ForEach(p.stages, id: \.name) { stage($0.name, $0.stage, height: 4) }
        small(BoxStatusText.pace(p), p.described.left == 0 ? theme.accent : theme.text)
        small(BoxStatusText.queueLine(p))
        if p.damaged > 0 {
          small("\(p.damaged) damaged \(p.damaged == 1 ? "photo" : "photos") moved to frames/damaged on the box; the deleting is yours",
            theme.warning)
        }
        if let check = BoxStatusText.checkLine(p) { small(check) }
      }
    }
  }

  private func stage(_ name: String, _ stage: BoxPipeline.Stage, height: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack {
        Text(name)
        Spacer()
        Text(stage.left == 0 ? "\(stage.done) · 100%" : "\(stage.percent)% · \(stage.left) left")
      }
      .font(theme.font(.caption2))
      .foregroundStyle(stage.left == 0 ? theme.accent : theme.textDim)
      GeometryReader { proxy in
        Rectangle().fill(theme.surface)
        Rectangle().fill(stage.left == 0 ? theme.accent : theme.accentDim)
          .frame(width: proxy.size.width * CGFloat(stage.percent) / 100)
      }
      .frame(height: height)
    }
    .accessibilityElement(children: .combine)
  }

  // MARK: The feeds

  private var feedsFold: some View {
    fold("feeds", BoxStatusText.feedsLine(detail.feeds, missing: detail.feedsMissing)) {
      if let report = detail.feeds {
        small(report.summary, report.state == "ok" ? theme.text : colour(BoxStatusText.tone(report.state)))
        let stale = BoxStatusText.stale(report, now: now)
        if !stale.isEmpty { small(stale, theme.warning) }
        ForEach(report.sections) { section($0, report.at) }
      }
    }
  }

  private func section(_ s: BoxFeedsReport.Section, _ reportAt: Int64) -> some View {
    let key = "feed.\(s.id)"
    let tone = BoxStatusText.tone(s.state)
    return Button {
      if folds.contains(key) { folds.remove(key) } else { folds.insert(key) }
    } label: {
      VStack(alignment: .leading, spacing: 3) {
        HStack {
          Text(BoxStatusText.mark(s.state)).foregroundStyle(colour(tone))
          Text(s.title)
          Spacer()
          Text(BoxStatusText.age(s, reportAt: reportAt, now: now)).foregroundStyle(theme.textDim)
        }
        .font(theme.font(.caption))
        small(s.line, tone == .warn || tone == .bad ? theme.warning : nil)
        if folds.contains(key) {
          if !s.every.isEmpty { small("expected \(s.every)") }
          ForEach(Array(s.rows.enumerated()), id: \.offset) { _, row in
            HStack(alignment: .top) {
              small(row.k)
              Spacer()
              small(row.v, (row.state ?? "").isEmpty || row.state == "ok" ? theme.text : colour(BoxStatusText.tone(row.state ?? "")))
            }
          }
        }
      }
      .multilineTextAlignment(.leading)
      .padding(.vertical, 5)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  // MARK: One daemon

  @ViewBuilder
  private func daemonPage(_ name: String) -> some View {
    Button("‹ box status") { detail.close() }
      .font(theme.font(.callout)).foregroundStyle(theme.accent).frame(minHeight: 32)
    TerminalSectionLabel(text: name)
    if let rows = detail.rows {
      let pick = BoxStatusText.pick(rows, all: showAll)
      if rows.isEmpty { small("nothing to say about this one yet") }
      ForEach(Array(pick.shown.enumerated()), id: \.offset) { _, row in
        if row.v.count > 24 {
          VStack(alignment: .leading, spacing: 2) { small(row.k); small(row.v, theme.text) }
        } else {
          HStack { small(row.k); Spacer(); small(row.v, theme.text) }
        }
      }
      if pick.hidden > 0 || showAll {
        Button(showAll ? "[ − fewer ]" : "[ + \(pick.hidden) more ]") { showAll.toggle() }
          .font(theme.font(.caption)).foregroundStyle(theme.accent).frame(minHeight: 32)
      }
    } else if detail.rowsFailed {
      small("! the box did not answer for this one", theme.warning)
    } else {
      BoxAsking()
    }
    if let stats = detail.stats {
      small(stats.day, theme.text)
      small("LAST ~100 MIN · 10s", theme.accentDim)
      BoxSparkline(points: stats.s10)
      small("LAST 24H · 1m", theme.accentDim)
      BoxSparkline(points: stats.s1m)
    } else if detail.statsFailed {
      small("no history: the sampler needs a few minutes of uptime", theme.warning)
    }
  }
}

/// The value where the target has one, its health code otherwise; a stretch that was not well is
/// drawn in the warning colour either way.
private struct BoxSparkline: View {
  @Environment(GhostTheme.self) private var theme
  let points: [BoxStatPoint]

  var body: some View {
    if points.count < 2 {
      Text("no samples yet").font(theme.font(.caption2)).foregroundStyle(theme.textDim)
    } else {
      Canvas { context, size in
        let values = points.contains { $0.v != 0 } ? points.map(\.v) : points.map { Double($0.c) }
        let low = values.min() ?? 0
        let span = max((values.max() ?? 0) - low, 0.001)
        func at(_ index: Int) -> CGPoint {
          CGPoint(
            x: size.width * CGFloat(index) / CGFloat(points.count - 1),
            y: size.height * (1 - CGFloat((values[index] - low) / span))
          )
        }
        var well = Path()
        var unwell = Path()
        for index in 1..<points.count {
          if points[index].c > 0 {
            unwell.move(to: at(index - 1)); unwell.addLine(to: at(index))
          } else {
            well.move(to: at(index - 1)); well.addLine(to: at(index))
          }
        }
        context.stroke(well, with: .color(theme.accent), lineWidth: 1.5)
        context.stroke(unwell, with: .color(theme.warning), lineWidth: 1.5)
      }
      .frame(height: 56)
      .padding(4)
      .background(theme.surface)
      .accessibilityLabel("History, \(points.count) samples, \(points.filter { $0.c > 0 }.count) not well")
    }
  }
}

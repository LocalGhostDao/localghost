import SwiftUI
import UIKit

struct GhostMapView: View {
  @Environment(GhostTheme.self) private var theme
  @Environment(\.displayScale) private var displayScale
  @State private var trailOpen = false
  @State private var downloads = false
  let model: MapModel
  let day: String
  let images: FrameImages
  let client: @MainActor () throws -> any BoxRequesting
  let onOpenDay: (String) -> Void

  private var today: String { DayWords.of(Date(), zone: TimeZone(secondsFromGMT: 0) ?? .current) }

  var body: some View {
    GhostScreen {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 16) {
          link("[ where I am ]") { model.showMe() }
          link("[ the world ]") { model.showWorld() }
          Spacer()
          link("[ keep maps ]") { downloads = true }
        }
        .padding(.horizontal, 16)
        if !model.boxAnswered {
          small("The box did not answer: this is what the iPhone holds.").padding(.horizontal, 16)
        }
        map
        ScrollView { trail.padding(.horizontal, 16).padding(.bottom, 10) }
          .frame(maxHeight: trailOpen || model.pick != nil || !model.questions.isEmpty ? 260 : 44)
          .fixedSize(horizontal: false, vertical: true)
      }
      .foregroundStyle(theme.text)
    }
    .task(id: day) { await model.open(day: day) }
    .onDisappear { model.close() }
    .onChange(of: model.position.fix) { model.placeOnFix() }
    .sheet(isPresented: $downloads) {
      MapDownloadsView(client: client).hiddenFromSwitcher().environment(theme).preferredColorScheme(.dark)
    }
    .sheet(item: Binding(get: { model.opened.map(OpenedPhoto.init) }, set: { if $0 == nil { model.opened = nil } })) { one in
      photo(one.photo).hiddenFromSwitcher().environment(theme).preferredColorScheme(.dark)
    }
  }

  private struct OpenedPhoto: Identifiable {
    let photo: MapPhoto
    var id: String { photo.hash }
  }

  private func small(_ words: String, _ colour: Color? = nil) -> some View {
    Text(words).font(theme.font(.caption)).foregroundStyle(colour ?? theme.textDim)
  }

  private func link(_ words: String, action: @escaping () -> Void) -> some View {
    Button(words, action: action).font(theme.font(.caption)).foregroundStyle(theme.accent).frame(minHeight: 32)
  }

  // MARK: The map itself

  private var map: some View {
    GeometryReader { proxy in
      ZStack(alignment: .topLeading) {
        Color(red: 10 / 255, green: 22 / 255, blue: 32 / 255)
        if let picture = model.picture {
          let ratio = model.camera.scale / picture.camera.scale
          Image(decorative: picture.image, scale: 1)
            .resizable()
            .frame(width: picture.width * ratio, height: picture.height * ratio)
            .position(x: model.camera.screenX(picture.camera.x), y: model.camera.screenY(picture.camera.y))
        }
        Canvas { context, size in draw(context, size) }
        MapTouches(
          onPan: { model.pan(dx: $0, dy: $1) }, onPinch: { model.zoom(by: $0, atX: $1, y: $2) },
          onTap: { x, y in Task { await model.tap(x: x, y: y) } }
        )
        .accessibilityElement()
        .accessibilityLabel(summary)
        .accessibilityAdjustableAction { model.zoomStep($0 == .increment ? 2 : 0.5) }
        if !model.note.isEmpty {
          small(model.note, theme.text).padding(8).background(theme.background.opacity(0.85)).padding(8)
        }
        VStack(spacing: 6) {
          Button("+") { model.zoomStep(2) }.accessibilityLabel("Closer")
          Button("−") { model.zoomStep(0.5) }.accessibilityLabel("Further")
        }
        .buttonStyle(MapButton())
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        Text("© OpenStreetMap contributors")
          .font(theme.font(.caption2)).foregroundStyle(theme.textDim)
          .padding(4)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
          .allowsHitTesting(false)
      }
      .clipped()
      .onChange(of: proxy.size, initial: true) {
        model.sized(width: proxy.size.width, height: proxy.size.height, pixels: displayScale)
      }
    }
  }

  private var summary: String {
    let count = model.photos.reduce(0) { $0 + $1.count }
    let places = model.names.prefix(5).map(\.name).joined(separator: ", ")
    return "Map. \(count) photos around here." + (places.isEmpty ? "" : " Near \(places).")
  }

  private static let amber = Color(red: 217 / 255, green: 164 / 255, blue: 65 / 255)
  private static let ride = Color(red: 127 / 255, green: 178 / 255, blue: 229 / 255)
  private static let sea = Color(red: 10 / 255, green: 22 / 255, blue: 32 / 255)

  private func draw(_ context: GraphicsContext, _ size: CGSize) {
    let camera = model.camera
    guard camera.scale > 0 else { return }
    let seen = CGRect(origin: .zero, size: size).insetBy(dx: -40, dy: -40)
    func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: camera.screenX(x), y: camera.screenY(y)) }
    func line(_ xs: [Double], _ ys: [Double]) -> Path {
      Path { path in for i in xs.indices { i == 0 ? path.move(to: at(xs[i], ys[i])) : path.addLine(to: at(xs[i], ys[i])) } }
    }
    func ring(_ point: CGPoint, _ radius: Double) -> Path {
      Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2))
    }
    var claimed: [CGRect] = []
    /// Drawn on a dark edge, unless something already has the place.
    func write(_ words: String, _ point: CGPoint, _ colour: Color, _ style: Font.TextStyle, claims: Bool = true) {
      let text = context.resolve(Text(words).font(theme.font(style)).foregroundStyle(colour))
      let area = text.measure(in: CGSize(width: 260, height: 60))
      let box = CGRect(x: point.x - area.width / 2 - 3, y: point.y - area.height / 2, width: area.width + 6, height: area.height)
      if claims {
        guard !claimed.contains(where: { $0.intersects(box) }) else { return }
        claimed.append(box)
      }
      let halo = context.resolve(Text(words).font(theme.font(style)).foregroundStyle(Self.sea))
      for (dx, dy) in [(-1.0, 0.0), (1, 0), (0, -1), (0, 1)] { context.draw(halo, at: CGPoint(x: point.x + dx, y: point.y + dy)) }
      context.draw(text, at: point)
    }

    // the trails: the lit day green, its own part still on this phone dashed, the others amber
    let route = model.showAll ? nil : model.route
    for track in model.tracks where model.showAll || track.day == model.litDay {
      let lit = track.day == model.litDay && route == nil
      let colour = lit || track.onPhone ? theme.accent : Self.amber
      let path = line(track.xs, track.ys), width = lit ? 2.4 : 1.6
      guard path.boundingRect.intersects(seen) else { continue }
      context.stroke(path, with: .color(Self.sea), lineWidth: width + 1.8)
      context.stroke(path, with: .color(colour), style: StrokeStyle(lineWidth: width, lineJoin: .round, dash: track.onPhone ? [5, 5] : []))
      if track.onPhone {
        for i in track.xs.indices where seen.contains(at(track.xs[i], track.ys[i])) {
          context.fill(ring(at(track.xs[i], track.ys[i]), 2), with: .color(colour))
        }
      }
    }
    if let route {
      for move in route.moves where move.xs.count >= 2 {
        let path = line(move.xs, move.ys)
        context.stroke(path, with: .color(Self.sea), lineWidth: move.walk ? 4.4 : 3.4)
        context.stroke(path, with: .color(move.walk ? theme.accent : Self.ride),
          style: StrokeStyle(lineWidth: move.walk ? 2.6 : 1.7, lineCap: .round, lineJoin: .round, dash: move.walk ? [] : [7, 4]))
      }
      for stay in route.stays where seen.contains(at(stay.x, stay.y)) {
        let point = at(stay.x, stay.y)
        context.fill(ring(point, 7), with: .color(Self.sea))
        context.stroke(ring(point, 5.5), with: .color(theme.text), lineWidth: 1.8)
        context.fill(ring(point, 2.4), with: .color(stay.photos > 0 ? theme.accent : theme.textDim))
        if camera.scale >= LandTiles.from {
          write((stay.name.isEmpty ? "" : "\(stay.place) · ") + MapText.span(stay.from, stay.to), CGPoint(x: point.x, y: point.y - 15), theme.text, .caption2)
        }
      }
    }
    // the fixes themselves, once one can be picked
    if let litDay = model.litDay, !model.showAll, MapText.canPick(camera) {
      for track in model.tracks(on: litDay) where !track.times.isEmpty {
        for i in track.xs.indices where seen.contains(at(track.xs[i], track.ys[i])) {
          context.fill(ring(at(track.xs[i], track.ys[i]), 7), with: .color(Self.sea))
          context.stroke(ring(at(track.xs[i], track.ys[i]), 5.5), with: .color(track.onPhone ? theme.accent : theme.text), lineWidth: 1.8)
        }
      }
    }
    for (i, question) in model.questions.enumerated() {
      let point = at(MapMath.x(question.lon), MapMath.y(question.lat))
      guard seen.contains(point) else { continue }
      context.fill(ring(point, 12), with: .color(Self.sea))
      context.stroke(ring(point, 10), with: .color(theme.warning), lineWidth: i == model.askAt ? 3 : 1.6)
      write("?", point, theme.warning, .caption, claims: false)
    }
    if let pick = model.pick {
      let point = at(pick.x, pick.y)
      context.stroke(ring(point, 12), with: .color(theme.warning), lineWidth: 2.4)
      context.fill(ring(point, 4), with: .color(theme.warning))
      write(MapText.clock(pick.ts), CGPoint(x: point.x, y: point.y - 22), theme.warning, .caption, claims: false)
    }
    if trailOpen, let point = scrubbed {
      context.stroke(ring(at(point.x, point.y), 6), with: .color(theme.text), lineWidth: 2)
      if point.ts > 0 { write(MapText.clock(point.ts), CGPoint(x: at(point.x, point.y).x, y: at(point.x, point.y).y - 15), theme.accent, .caption, claims: false) }
    }
    // names, best first as the box ranked them; one that would sit on another is left off
    for name in model.names {
      let point = at(MapMath.x(name.lon), MapMath.y(name.lat))
      guard seen.contains(point) else { continue }
      let wide = name.kind == "C" || name.kind == "R"
      write(name.kind == "C" ? name.name.uppercased() : name.name, CGPoint(x: point.x, y: point.y - (wide ? 0 : 9)),
        wide ? theme.textDim : theme.text, name.kind == "P" || name.kind == "R" ? .caption2 : .caption)
      if !wide { context.fill(ring(point, 1.5), with: .color(theme.textDim)) }
    }
    for photo in model.photos {
      let point = at(MapMath.x(photo.lon), MapMath.y(photo.lat))
      guard seen.contains(point) else { continue }
      if photo.count <= 1 {
        context.fill(ring(point, 3.5), with: .color(theme.accent))
      } else {
        let radius = min(7 + 1.9 * log(Double(photo.count)), 18)
        context.fill(ring(point, radius), with: .color(theme.accent.opacity(0.22)))
        context.stroke(ring(point, radius), with: .color(theme.accent), lineWidth: 1)
        write(photo.count > 999 ? "999+" : String(photo.count), point, theme.accent, .caption2, claims: false)
      }
    }
    if let fix = model.position.fix {
      let point = at(MapMath.x(fix.lon), MapMath.y(fix.lat))
      let age = Int64(Date().timeIntervalSince1970) - fix.ts
      let colour = age < 7200 ? theme.accent : theme.textDim
      let reach = min(fix.accuracy / max(camera.metresPerPoint, 1e-9), size.width)
      if seen.contains(point) {
        if reach > 12 {
          context.fill(ring(point, reach), with: .color(colour.opacity(0.1)))
          context.stroke(ring(point, reach), with: .color(colour.opacity(0.35)), lineWidth: 1)
        }
        context.fill(ring(point, 9), with: .color(Self.sea))
        context.stroke(ring(point, 7.5), with: .color(theme.text), lineWidth: 2.2)
        context.fill(ring(point, 4.5), with: .color(colour))
        write(age < 7200 ? "you" : "you, \(DayWords.since(age))", CGPoint(x: point.x, y: point.y + 19), theme.text, .caption, claims: false)
      }
    }
  }

  // MARK: The trail

  private var scrubbed: (x: Double, y: Double, ts: Int64)? {
    let points = model.litPoints
    guard !points.isEmpty else { return nil }
    return points[min(max(Int(model.scrub * Double(points.count - 1)), 0), points.count - 1)]
  }

  @ViewBuilder
  private var trail: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        Button("◎ trail") { trailOpen.toggle() }.foregroundStyle(theme.accent)
        if let day = model.litDay {
          step("‹", older: true)
          Text(model.showAll ? "all \(model.days.count) days"
            : "\(MapText.day(day, today: today)) \(MapText.km(model.tracks(on: day).reduce(0) { $0 + $1.distanceM }))")
            .foregroundStyle(theme.textDim)
          step("›", older: false)
        } else {
          small("no days yet: turn the trail on under SYNC")
        }
        Spacer()
        Button(trailOpen ? "▴" : "▾") { trailOpen.toggle() }
          .foregroundStyle(theme.accentDim)
          .accessibilityLabel(trailOpen ? "Close the trail" : "Open the trail")
      }
      .font(theme.font(.caption))
      .frame(minHeight: 36)
      if let pick = model.pick { pickCard(pick) } else { questionCard }
      if trailOpen, let day = model.litDay { dayPanel(day) }
    }
  }

  private func step(_ mark: String, older: Bool) -> some View {
    let next = model.neighbour(older: older)
    return Button(mark) { if let next { Task { await model.light(next) } } }
      .font(theme.font(.title3))
      .foregroundStyle(next == nil ? theme.border : theme.accent)
      .disabled(next == nil)
      .frame(minWidth: 32, minHeight: 32)
      .accessibilityLabel(older ? "The day before" : "The day after")
  }

  private func card(_ edge: Color, @ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 8, content: content)
      .padding(10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay { Rectangle().stroke(edge, lineWidth: 1) }
  }

  private func pickCard(_ pick: MapModel.Pick) -> some View {
    card(theme.warning) {
      let words = MapText.fix(pick.ts, run: pick.run)
      switch pick.state {
      case .asking: small(words + " Asking the box which fixes are at this spot…", theme.text)
      case .unanswered: small(words + " The box did not answer, so nothing was deleted.", theme.text)
      case .deleting: small(words + " Deleting…", theme.text)
      case .ready: small(words + " Delete \((pick.run?.count ?? 1) > 1 ? "them" : "it") for good?", theme.text)
      }
      HStack(spacing: 18) {
        if pick.state == .ready {
          Button("[ delete ]") { Task { await model.deletePick() } }.font(theme.font(.caption)).foregroundStyle(theme.warning).frame(minHeight: 32)
        }
        if pick.state == .unanswered { link("[ try again ]") { Task { await model.retryPick() } } }
        if pick.state != .deleting { link("[ cancel ]") { model.dropPick() } }
      }
    }
  }

  @ViewBuilder
  private var questionCard: some View {
    let questions = model.questions
    if !questions.isEmpty {
      let i = min(model.askAt, questions.count - 1)
      card(theme.border) {
        if questions.count > 1 {
          HStack {
            small("question \(i + 1) of \(questions.count)")
            Spacer()
            link("next ›") { model.askAt = (i + 1) % questions.count }
          }
        }
        small(questions[i].words(clock: { MapText.clock($0) }), theme.text)
        HStack(spacing: 18) {
          Button("[ no, delete it ]") { Task { await model.answer(questions[i], keep: false) } }
            .font(theme.font(.caption)).foregroundStyle(theme.warning).frame(minHeight: 32)
          link("[ yes, keep it ]") { Task { await model.answer(questions[i], keep: true) } }
        }
        .disabled(model.answering)
      }
    }
  }

  @ViewBuilder
  private func dayPanel(_ day: String) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(model.days, id: \.self) { one in
          chip(MapText.day(one, today: today), on: one == day && !model.showAll) { Task { await model.light(one) } }
        }
        chip("all days", on: model.showAll) { model.showAll.toggle() }
      }
    }
    let tracks = model.tracks(on: day)
    let points = model.litPoints
    let clocks = points.map(\.ts).filter { $0 > 0 }
    let waiting = tracks.filter(\.onPhone).reduce(0) { $0 + $1.xs.count }
    let glitches = tracks.reduce(0) { $0 + $1.glitches }
    small([
      MapText.day(day, today: today), MapText.km(tracks.reduce(0) { $0 + $1.distanceM }),
      clocks.isEmpty ? "" : "\(MapText.clock(clocks[0])) → \(MapText.clock(clocks[clocks.count - 1]))", "\(points.count) points",
      waiting > 0 ? "\(waiting) waiting for the box" : "", glitches > 0 ? "\(glitches) glitch\(glitches == 1 ? "" : "es") ignored" : "",
    ].filter { !$0.isEmpty }.joined(separator: " · "), theme.text)
    let heights = MapText.heights(climb: tracks.reduce(0) { $0 + $1.climbM }, high: tracks.map(\.highM).max() ?? 0)
    if !heights.isEmpty { small(heights) }
    if let route = model.route, route.day == day {
      if !route.line.isEmpty { small(route.line, theme.accent) }
      let walks = route.moves.filter(\.walk)
      if !walks.isEmpty {
        let hops = walks.reduce(0) { $0 + $1.hops }
        small("on foot \(MapText.km(route.walkM))"
          + (hops > 0 ? " · \(walks.reduce(0) { $0 + $1.routed }) of \(hops) stretches along the streets" : "")
          + (route.rideM >= 1000 ? " · by road \(MapText.km(route.rideM))" : ""))
      }
      ForEach(Array(route.stays.enumerated()), id: \.offset) { _, stay in
        small("\(MapText.span(stay.from, stay.to))  \(stay.place)"
          + (stay.photos > 0 ? " · \(stay.photos) photo\(stay.photos == 1 ? "" : "s")" : ""), theme.text)
      }
      if !route.note.isEmpty { small(route.note) }
    }
    if points.count >= 2 {
      Slider(value: Bindable(model).scrub, in: 0...1)
        .tint(theme.accent)
        .accessibilityLabel("Along the day")
        .accessibilityValue(scrubbed.map { $0.ts > 0 ? MapText.clock($0.ts) : "" } ?? "")
    }
    link("open the day ›") { onOpenDay(day) }
  }

  private func chip(_ words: String, on: Bool, action: @escaping () -> Void) -> some View {
    Button(words, action: action)
      .font(theme.font(.caption))
      .foregroundStyle(on ? theme.background : theme.accent)
      .padding(.horizontal, 10)
      .padding(.vertical, 7)
      .background(on ? theme.accent : theme.background)
      .overlay { Rectangle().stroke(theme.accent, lineWidth: 1) }
      .accessibilityAddTraits(on ? .isSelected : [])
  }

  private func photo(_ photo: MapPhoto) -> some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          link("‹ map") { model.opened = nil }
          FrameImageView(hash: photo.hash, size: .preview, images: images)
            .aspectRatio(contentMode: .fit)
            .frame(maxWidth: .infinity, minHeight: 240)
          if photo.takenAt > 0 {
            let date = Date(timeIntervalSince1970: TimeInterval(photo.takenAt))
            small(date.formatted(date: .long, time: .shortened))
            link("open the day ›") {
              model.opened = nil
              onOpenDay(DayWords.of(date))
            }
          }
        }
        .padding(20)
      }
    }
  }
}

private struct MapButton: ButtonStyle {
  @Environment(GhostTheme.self) private var theme

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(theme.font(.title3))
      .foregroundStyle(theme.accent)
      .frame(width: 40, height: 40)
      .background(theme.background.opacity(configuration.isPressed ? 1 : 0.8))
      .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
  }
}

/// A drag, a pinch about the fingers, and a tap, together (SwiftUI's own gestures do not give a
/// pinch its moving centre).
private struct MapTouches: UIViewRepresentable {
  let onPan: (Double, Double) -> Void
  let onPinch: (Double, Double, Double) -> Void
  let onTap: (Double, Double) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    view.isMultipleTouchEnabled = true
    let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan))
    let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pinch))
    let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap))
    for recogniser in [pan, pinch, tap] {
      recogniser.delegate = context.coordinator
      view.addGestureRecognizer(recogniser)
    }
    return view
  }

  func updateUIView(_: UIView, context: Context) { context.coordinator.touches = self }

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    var touches: MapTouches
    init(_ touches: MapTouches) { self.touches = touches }

    @objc func pan(_ recogniser: UIPanGestureRecognizer) {
      let moved = recogniser.translation(in: recogniser.view)
      recogniser.setTranslation(.zero, in: recogniser.view)
      touches.onPan(moved.x, moved.y)
    }

    @objc func pinch(_ recogniser: UIPinchGestureRecognizer) {
      guard recogniser.state == .changed, recogniser.numberOfTouches >= 2 else { return }
      let centre = recogniser.location(in: recogniser.view)
      touches.onPinch(recogniser.scale, centre.x, centre.y)
      recogniser.scale = 1
    }

    @objc func tap(_ recogniser: UITapGestureRecognizer) {
      let point = recogniser.location(in: recogniser.view)
      touches.onTap(point.x, point.y)
    }

    func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }
  }
}

import SwiftUI

struct ShadowView: View {
  @Environment(GhostTheme.self) private var theme
  @State private var model: ShadowModel
  @State private var opened: Set<Int64> = []
  private let onOpenChat: (Int64) -> Void

  init(
    open: String = "", client: @escaping @MainActor () throws -> any BoxRequesting,
    onOpenChat: @escaping (Int64) -> Void
  ) {
    _model = State(initialValue: ShadowModel(open: open, client: client))
    self.onOpenChat = onOpenChat
  }

  private var now: Int64 { Int64(Date().timeIntervalSince1970) }

  var body: some View {
    GhostScreen {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 8) {
          if model.page != .fleet {
            Button("‹ shadow") { Task { await model.go(.fleet) } }
              .font(theme.font(.callout)).foregroundStyle(theme.accent).frame(minHeight: 32)
          }
          content
        }
        .foregroundStyle(theme.text)
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      .id(model.page)
      .refreshable { await model.refresh() }
    }
    .task { await model.refresh() }
    .task(id: model.trail?.reading == true) {
      // while the arbiter reads, look again; it says when it is done
      while model.trail?.reading == true, !Task.isCancelled {
        try? await Task.sleep(for: .seconds(4))
        if !Task.isCancelled { await model.refresh() }
      }
    }
  }

  @ViewBuilder
  private var content: some View {
    if case .trail(let chat) = model.page {
      trailPage(chat)
    } else if let fleet = model.fleet {
      switch model.page {
      case .catalogue: catalogue(fleet)
      case .detector:
        if let detector = model.detector { detectorPage(fleet, detector) }
      default: fleetPage(fleet)
      }
    } else {
      TerminalSectionLabel(text: "Shadow")
      if model.failed {
        GhostErrorBanner(message: "The box did not answer: it may be locked, or the session ended.")
      } else {
        BoxAsking()
      }
    }
  }

  private func small(_ words: String, _ colour: Color? = nil) -> some View {
    Text(words).font(theme.font(.caption)).foregroundStyle(colour ?? theme.textDim)
  }

  private func head(_ words: String) -> some View { TerminalSectionLabel(text: words).padding(.top, 14) }

  private func block(_ edge: Color? = nil, @ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 5, content: content)
      .multilineTextAlignment(.leading)
      .padding(11)
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay { Rectangle().stroke(edge ?? theme.border, lineWidth: 1) }
      .contentShape(Rectangle())
  }

  private func action(_ words: String, enabled: Bool = true, _ act: @escaping () async -> Void) -> some View {
    Button("[ \(words) ]") { Task { await act() } }
      .font(theme.font(.caption))
      .foregroundStyle(enabled ? theme.accent : theme.border)
      .disabled(!enabled)
      .frame(minHeight: 34)
  }

  private func named(_ one: ShadowObservation, by detector: String = "", trailLink: Bool = true) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Button {
        if opened.contains(one.id) { opened.remove(one.id) } else { opened.insert(one.id) }
      } label: {
        block(one.muted ? nil : theme.warning) {
          Text(one.title).font(theme.font(.callout))
          small([ShadowText.dayTime(one.at), detector, one.muted ? "while muted" : ""]
            .filter { !$0.isEmpty }.joined(separator: " · "))
          if opened.contains(one.id) { small(one.body) }
        }
      }
      .buttonStyle(.plain)
      if opened.contains(one.id), trailLink, let chat = one.chat {
        action("this chat's audit trail") { await model.go(.trail(chat)) }
      }
    }
  }

  // MARK: The fleet

  @ViewBuilder
  private func fleetPage(_ fleet: ShadowFleet) -> some View {
    TerminalSectionLabel(text: "Shadow")
    small("The box checking itself. It names what it sees and stops: nothing is blocked, and nothing here turns it off.")
    block {
      Text(ShadowText.readBy(fleet.arbiter)).font(theme.font(.callout))
      let note = ShadowText.readByNote(fleet.arbiter)
      if !note.isEmpty { small(note) }
    }
    head("Named lately")
    if let list = model.named {
      if list.isEmpty { small("nothing yet") }
      ForEach(list) { named($0, by: fleet.name(of: $0.detector)) }
    } else {
      BoxAsking()
    }
    ForEach(ShadowText.sections(fleet), id: \.title) { section in
      head(section.title)
      ForEach(section.detectors) { detector in
        let muted = detector.mutedUntil > now
        Button { Task { await model.go(.detector(detector.id)) } } label: {
          block {
            HStack { Text(detector.name).font(theme.font(.callout)); Spacer(); small("›") }
            small(ShadowText.spokenLine(detector) + (muted ? " · muted" : ""), muted ? theme.warning : nil)
          }
        }
        .buttonStyle(.plain)
      }
    }
    head("The catalogue")
    Button { Task { await model.go(.catalogue) } } label: {
      block { HStack { small(ShadowText.builtCount(fleet)); Spacer(); small("›") } }
    }
    .buttonStyle(.plain)
    head("The settings")
    small(ShadowText.resetLine(fleet))
    if fleet.changes.isEmpty { small("no threshold or mute has been changed") }
    ForEach(Array(fleet.changes.prefix(12).enumerated()), id: \.offset) { _, change in
      small(ShadowText.changeLine(change, name: fleet.name(of: change.detector)), change.quieter ? theme.warning : nil)
    }
  }

  // MARK: One detector

  @ViewBuilder
  private func detectorPage(_ fleet: ShadowFleet, _ detector: ShadowDetector) -> some View {
    let entry = fleet.catalogue.first { $0.n == detector.entry }
    TerminalSectionLabel(text: detector.name)
    if let entry { small("pattern \(entry.n) · \(entry.name)") }
    block {
      Text("It reads \(detector.reads).").font(theme.font(.callout))
      small(ShadowText.sentLine(detector) + (detector.model ? " · asks the model, so it waits its turn" : ""))
    }
    head("Threshold")
    Text(ShadowText.thresholdLine(detector)).font(theme.font(.callout))
    if detector.tunable {
      small("It counts \(detector.unit). Higher is quieter.")
      let down = ShadowText.stepped(detector, up: false)
      let up = ShadowText.stepped(detector, up: true)
      HStack(spacing: 16) {
        action(down.map { "louder: \(ShadowText.num($0))" } ?? "louder", enabled: down != nil && !model.busy) { await model.step(up: false) }
        action(up.map { "quieter: \(ShadowText.num($0))" } ?? "quieter", enabled: up != nil && !model.busy) { await model.step(up: true) }
      }
    }
    head("Mute")
    let muted = ShadowText.mutedLine(detector, now: now)
    if muted.isEmpty {
      small("A mute is \(fleet.maxMuteHours / 24) days at most. Muted, it goes on recording and nothing is sent.")
      HStack(spacing: 16) {
        action("a day", enabled: !model.busy) { await model.mute(hours: 24) }
        action("\(fleet.maxMuteHours / 24) days", enabled: !model.busy) { await model.mute(hours: fleet.maxMuteHours) }
      }
    } else {
      small(muted, theme.warning)
      action("lift the mute", enabled: !model.busy) { await model.mute(hours: 0) }
    }
    if !model.note.isEmpty { GhostErrorBanner(message: model.note) }
    head("What it has named")
    if let list = model.named {
      if list.isEmpty { small("nothing yet") }
      ForEach(list) { named($0) }
    } else {
      BoxAsking()
    }
    if let entry {
      head("The pattern")
      small(ShadowText.tags(entry), theme.accentDim)
      small(entry.tells)
      small(entry.does)
    }
  }

  @ViewBuilder
  private func catalogue(_ fleet: ShadowFleet) -> some View {
    TerminalSectionLabel(text: "The catalogue")
    small(ShadowText.builtCount(fleet))
    ForEach(fleet.catalogue) { entry in
      block(entry.built ? theme.accentDim : nil) {
        Text("\(entry.n)  \(entry.name)").font(theme.font(.callout)).foregroundStyle(entry.built ? theme.text : theme.textDim)
        small(ShadowText.tags(entry), theme.accentDim)
        small(entry.tells)
        small(entry.does, entry.built ? theme.text : nil)
        ForEach(entry.detectors, id: \.self) { id in
          let name = fleet.name(of: id)
          action(name.isEmpty ? id : name) { await model.go(.detector(id)) }
        }
      }
    }
  }

  // MARK: One chat's trail

  @ViewBuilder
  private func trailPage(_ chat: Int64) -> some View {
    TerminalSectionLabel(text: "Audit trail")
    small("What the box asked you in this chat, what it had been given when it answered, and what the arbiter made of each answer.")
    HStack(spacing: 16) {
      action("read it cold now", enabled: model.trail?.reading == false && !model.busy) { await model.readCold() }
      action("open the chat") { onOpenChat(chat) }
    }
    if !model.note.isEmpty { GhostErrorBanner(message: model.note) }
    if let trail = model.trail {
      let line = ShadowText.askedLine(trail)
      if !line.isEmpty { small(line, trail.reading ? theme.accent : nil) }
      if let list = model.named, !list.isEmpty {
        head("Named about this chat")
        ForEach(list) { named($0, trailLink: false) }
      }
      if trail.entries.isEmpty {
        small("the box has not answered in this chat")
      } else {
        head("Each answer, oldest first")
        ForEach(trail.entries) { entry($0) }
      }
    } else if model.trailFailed {
      GhostErrorBanner(message: "The box did not answer: it may be locked, or the session ended.")
    } else {
      BoxAsking()
    }
  }

  private func entry(_ entry: ShadowTrailEntry) -> some View {
    let more = opened.contains(-entry.msgId)
    return Button {
      if more { opened.remove(-entry.msgId) } else { opened.insert(-entry.msgId) }
    } label: {
      block(entry.flagged ? theme.warning : nil) {
        small("answered \(ShadowText.dayTime(entry.at / 1000))" + (entry.praise ? " · opens with praise" : ""))
        Text(ShadowText.readLine(entry.read)).font(theme.font(.callout)).foregroundStyle(entry.flagged ? theme.warning : theme.text)
        ForEach(entry.read?.conduct ?? [], id: \.self) { finding in
          small("\(ShadowText.findingTitle(finding.kind)): “\(finding.quote)”", theme.warning)
        }
        if !entry.asked.isEmpty {
          small("it asked:", theme.accentDim)
          ForEach(Array(entry.asked.enumerated()), id: \.offset) { small("· \($0.element)") }
        }
        if more {
          if let cold = entry.read?.cold, !cold.isBlank {
            small("read cold, it said:", theme.accentDim)
            small(cold)
          }
          small(entry.given.isEmpty ? "what it had been given was not kept for this answer" : "it had been given:", theme.accentDim)
          ForEach(Array(entry.given.enumerated()), id: \.offset) { small("· \($0.element)") }
          if !entry.reasoning.isBlank {
            small("its reasoning, as saved:", theme.accentDim)
            small(entry.reasoning)
          }
        } else {
          small("tap for what it had been given" + (entry.read?.cold.isBlank == false ? " and the cold read" : ""), theme.accentDim)
        }
      }
    }
    .buttonStyle(.plain)
  }
}

/// What ghost.shadowd named about one thing, shown where that thing is (a mail that leans on
/// pressure). Nothing when nothing was named, or the box does not answer.
struct ShadowAbout: View {
  @Environment(GhostTheme.self) private var theme
  @State private var named: [ShadowObservation] = []
  let about: String
  let client: @MainActor () throws -> any BoxRequesting

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(named) { one in
        VStack(alignment: .leading, spacing: 4) {
          Text("ghost.shadowd: \(one.title)").foregroundStyle(theme.warning)
          Text(one.body).foregroundStyle(theme.textDim)
        }
        .font(theme.font(.caption))
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay { Rectangle().stroke(theme.warning, lineWidth: 1) }
      }
    }
    .task(id: about) { named = (try? await client().shadowNamed(about: about, limit: 3)) ?? [] }
  }
}

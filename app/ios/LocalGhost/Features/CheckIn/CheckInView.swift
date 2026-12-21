import SwiftUI

/// THE DAILY CHECK-IN: which day, the last two weeks, the feelings and why (typed or said), or what
/// was said and the day as the box tells it; under that the past ones and every voice note. No
/// streaks and no count of missed days: an empty day is a dot.
struct CheckInView: View {
  @Environment(GhostTheme.self) private var theme
  @State private var model: CheckInModel
  @State private var voicesOpen = false
  private let client: @MainActor () throws -> any BoxRequesting
  private let onOpenDay: (String) -> Void

  init(client: @escaping @MainActor () throws -> any BoxRequesting, onOpenDay: @escaping (String) -> Void) {
    self.client = client
    self.onOpenDay = onOpenDay
    _model = State(initialValue: CheckInModel(client: client))
  }

  var body: some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          if let past = model.past {
            pastPage(past)
          } else {
            today
          }
        }
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      .scrollDismissesKeyboard(.interactively)
      .refreshable { await model.refresh() }
    }
    .task { await model.start() }
  }

  // MARK: The page

  @ViewBuilder
  private var today: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(DayWords.heading(model.day)).font(theme.font(.title3, weight: .semibold))
      small(Feelings.subtitle(model.ago))
    }
    HStack(spacing: 6) {
      daySwitch("yesterday", model.yesterday)
      daySwitch("today", model.today)
      if model.day != model.today, model.day != model.yesterday { daySwitch(model.ago, model.day) }
    }
    strip
    if model.rows == nil {
      BoxAsking()
    } else if model.isDone(model.day) {
      done
    } else {
      form
    }
    past
    voices
  }

  private func daySwitch(_ label: String, _ day: String) -> some View {
    let on = model.day == day
    return Button(label) { Task { await model.choose(day) } }
      .font(theme.font(.caption))
      .foregroundStyle(on ? theme.background : theme.textDim)
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .background(on ? theme.accent : theme.background)
      .overlay { Rectangle().stroke(on ? theme.accent : theme.border, lineWidth: 1) }
  }

  private var strip: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 4) {
        ForEach(model.strip) { cell in
          let chosen = cell.day == model.day
          let told = cell.checked || model.isDone(cell.day)
          Button {
            Task {
              if told, cell.day != model.today { await model.openPast(cell.day) } else { await model.choose(cell.day) }
            }
          } label: {
            VStack(spacing: 1) {
              Text(Feelings.mark(cell.tone)).font(theme.font(.callout)).foregroundStyle(tone(cell.tone, cell.checked))
              Text(Feelings.dayNumber(cell.day)).font(theme.font(.caption2)).foregroundStyle(chosen ? theme.accent : theme.textDim)
              Text(Feelings.weekdayInitial(cell.day)).font(theme.font(.caption2)).foregroundStyle(chosen ? theme.accent : theme.border)
            }
            .minimumScaleFactor(0.6)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(told ? theme.surface : theme.background)
            .overlay { Rectangle().stroke(chosen ? theme.accent : theme.border.opacity(told ? 1 : 0.5), lineWidth: 1) }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel("\(DayWords.heading(cell.day)), \(cell.checked ? (cell.tone.isEmpty ? "checked in" : cell.tone) : "empty")")
        }
      }
      Text("▲ bright  ● easy  ◆ tense  ▼ heavy  ◇ mind").font(theme.font(.caption2)).foregroundStyle(theme.textDim)
      Text("tap a day · an empty one to fill it in").font(theme.font(.caption2)).foregroundStyle(theme.textDim)
    }
  }

  // MARK: The form

  @ViewBuilder
  private var form: some View {
    if !model.lastFelt.isEmpty { small(model.lastFelt) }
    Text("how are you feeling?").font(theme.font(.headline))
    small("\(model.picked.count) of \(Feelings.maxPicks)"
      + (model.suggested.isEmpty ? "" : " · marks the box's guess from your day (sleep, steps, places)"))
    ForEach(Feelings.groups) { group in
      VStack(alignment: .leading, spacing: 6) {
        Text("\(Feelings.mark(group.label)) \(group.label)").font(theme.font(.caption)).foregroundStyle(tone(group.label, true))
        Text(group.hint).font(theme.font(.caption2)).foregroundStyle(theme.textDim)
        chips(group.feelings, picked: model.picked, guessed: model.suggested, usual: model.usual) { model.toggle($0) }
      }
      .padding(10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
    }
    VStack(alignment: .leading, spacing: 8) {
      Text("why?").font(theme.font(.headline))
      TextField("", text: Bindable(model).why,
        prompt: Text("prefilled from your day once the box answers · edit freely").foregroundStyle(theme.textDim), axis: .vertical)
        .font(theme.font(.callout))
        .lineLimit(2...12)
        .tint(theme.accent)
        .padding(10)
        .background(theme.background)
        .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
        .accessibilityIdentifier("checkin.why")
      small("or say it")
      VoiceRecorderView(hint: "a minute about the day, in your own words · kept and transcribed on your box", client: client)
    }
    .padding(12)
    .background(theme.surface)
    .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }

    let recording = VoiceRecorder.shared.recording && !VoiceRecorder.shared.ask
    small(recording ? "stop the recording to save" : model.summary(take: VoiceRecorder.shared.note))
    GhostButton(title: model.saving ? "Saving…" : "Save check-in", wrapsTitle: true) {
      Task {
        let take = VoiceRecorder.shared.note
        guard await model.save(take: take) else { return }
        if take != nil {
          VoicePlayback.shared.stop()
          VoiceRecorder.shared.taken()
        }
        await model.afterSave()
      }
    }
    .disabled(recording || !model.canSave(take: VoiceRecorder.shared.note))
    .accessibilityIdentifier("checkin.save")
    if let message = model.message { GhostErrorBanner(message: message) }
  }

  private func chips(
    _ words: [String], picked: [String], guessed: [String], usual: Set<String> = [], onTap: ((String) -> Void)? = nil
  ) -> some View {
    FlowRows {
      ForEach(words, id: \.self) { word in
        let on = picked.contains(word)
        Button { onTap?(word) } label: {
          Text((guessed.contains(word) ? "·" : "") + word)
            .font(theme.font(.caption))
            .foregroundStyle(on ? theme.background : usual.contains(word) ? theme.text : theme.textDim)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(on ? theme.accent : theme.background)
            .overlay { Rectangle().stroke(on ? theme.accent : theme.border, lineWidth: 1) }
        }
        .buttonStyle(.plain)
        .disabled(onTap == nil)
        .accessibilityAddTraits(on ? .isSelected : [])
      }
    }
  }

  // MARK: Checked in

  @ViewBuilder
  private var done: some View {
    let row = model.row(model.day)
    VStack(alignment: .leading, spacing: 8) {
      let mark = row.map { Feelings.tone($0.feelings, preselected: $0.preselected) } ?? ""
      Text((mark.isEmpty ? "" : Feelings.mark(mark) + " ") + "checked in")
        .font(theme.font(.headline))
        .foregroundStyle(theme.accent)
      if let row {
        let picks = Feelings.picks(row.feelings)
        if !picks.isEmpty { chips(picks, picked: picks, guessed: Feelings.picks(row.preselected)) }
        if !row.why.isEmpty { Text(row.why).font(theme.font(.callout)) }
      } else {
        small("on its way into the journal · here within a minute")
      }
      noteCards(model.said(model.day))
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(theme.surface)
    .overlay { Rectangle().stroke(theme.accent, lineWidth: 1) }

    TerminalSectionLabel(text: "Your day, as the box tells it")
    story
    VoiceRecorderView(
      hint: "more to say about \(model.dayWord) · added to the check-in, transcribed on your box",
      saveLabel: "Add to \(model.dayWord)'s check-in", client: client,
      onSave: { take in
        Task {
          await model.add(take: take)
          VoiceRecorder.shared.taken()
        }
      }
    )
  }

  @ViewBuilder
  private var story: some View {
    switch model.story {
    case .reading: BoxAsking()
    case .writing:
      small("writing up your day from the photos, the trail, the health sync, your voice note and what you just said… a minute or two")
    case .failed:
      small("! the box did not answer · the day is written by the nightly pass anyway; it will be here tomorrow, and in MEMORIES")
    case .empty:
      small("nothing to tell yet · the day is written once there are photos, a trail or a check-in on the box")
    case .told(let story):
      if !story.title.isEmpty { Text(story.title).font(theme.font(.headline)) }
      Text(story.summary).font(theme.font(.callout)).textSelection(.enabled)
      small(story.byModel
        ? "written by the box's model from the day's facts · it is in MEMORIES"
        : "the day's facts, in the box's plain words · the model writes it up in the evening pass")
    }
  }

  private func noteCards(_ notes: [VoiceNoteRow], deletable: Bool = false) -> some View {
    ForEach(notes) { note in
      VoiceNoteCard(
        note: note, status: model.status(note),
        local: model.notes.pending.contains { $0.id == note.id } ? model.notes.audio(note.id) : nil,
        client: client,
        onDelete: deletable ? { Task { await model.deleteVoice(note) } } : nil
      )
    }
  }

  // MARK: The past

  @ViewBuilder
  private var past: some View {
    if !model.older.isEmpty {
      TerminalSectionLabel(text: "Past check-ins").padding(.top, 12)
      if !model.monthLine.isEmpty { small("this month · " + model.monthLine) }
      ForEach(model.older) { row in
        let group = Feelings.tone(row.feelings, preselected: row.preselected)
        let picks = Feelings.picks(row.feelings)
        Button { Task { await model.openPast(row.day) } } label: {
          HStack(spacing: 8) {
            Text(Feelings.mark(group)).foregroundStyle(tone(group, true)).frame(width: 16)
            Text(DayWords.short(row.day)).foregroundStyle(theme.textDim).frame(width: 90, alignment: .leading)
            Text(picks.isEmpty ? "(no feeling picked)" : picks.joined(separator: ", ")).lineLimit(1)
            Spacer(minLength: 0)
            if !row.voices.isEmpty {
              Text(row.voices.count > 1 ? "◍\(row.voices.count)" : "◍").foregroundStyle(theme.textDim)
            }
            Text("›").foregroundStyle(theme.accent)
          }
          .font(theme.font(.caption))
          .padding(.vertical, 6)
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    } else if model.rows != nil, model.row(model.day) == nil {
      small("no check-ins yet · the first one starts the strip")
    }
  }

  @ViewBuilder
  private var voices: some View {
    let waiting = model.notes.pending
    let count = waiting.count + (model.voices?.count ?? 0)
    Button(voicesOpen ? "[ − voice notes ]" : "[ + voice notes\(count > 0 ? " (\(count))" : "") · what you said, transcribed on your box ]") {
      voicesOpen.toggle()
      if voicesOpen { Task { await model.loadVoices() } }
    }
    .font(theme.font(.caption))
    .foregroundStyle(theme.accent)
    .multilineTextAlignment(.leading)
    .padding(.top, 12)
    if voicesOpen {
      noteCards(waiting.map(VoiceNoteRow.init(waiting:)), deletable: true)
      if let voices = model.voices {
        if voices.isEmpty, waiting.isEmpty { small("none yet · record one with the check-in above") }
        noteCards(voices, deletable: true)
      } else if model.voicesFailed {
        GhostErrorBanner(message: "The box did not answer: is it unlocked?")
      } else {
        BoxAsking()
      }
    }
  }

  @ViewBuilder
  private func pastPage(_ day: String) -> some View {
    Button("‹ check-in") { Task { await model.closePast() } }
      .font(theme.font(.caption))
      .foregroundStyle(theme.accent)
    Text(DayWords.heading(day)).font(theme.font(.title3, weight: .semibold))
    small(DayWords.ago(day, today: model.today))
    if let row = model.row(day) {
      let picks = Feelings.picks(row.feelings)
      let guessed = Feelings.picks(row.preselected)
      TerminalSectionLabel(text: "Felt")
      if picks.isEmpty {
        small("no feeling picked")
      } else {
        chips(picks, picked: picks, guessed: guessed)
        if guessed.contains(where: picks.contains) { small("· was the box's guess from the day, left standing") }
      }
      if !row.why.isEmpty {
        TerminalSectionLabel(text: "Why")
        Text(row.why).font(theme.font(.callout)).textSelection(.enabled)
      }
      if !model.said(day).isEmpty {
        TerminalSectionLabel(text: "Said")
        noteCards(model.said(day))
      }
    } else {
      small("no check-in on this day")
    }
    TerminalSectionLabel(text: "The day, as the box told it")
    story
    GhostButton(title: "The whole day", wrapsTitle: true) { onOpenDay(day) }
  }

  // MARK: Pieces

  private func small(_ text: String) -> some View {
    Text(text).font(theme.font(.caption)).foregroundStyle(theme.textDim)
  }

  private func tone(_ group: String, _ checked: Bool) -> Color {
    guard checked else { return theme.border }
    switch group {
    case "bright", "easy": return theme.accent
    case "tense": return theme.warning
    case "mind": return theme.text
    default: return theme.textDim
    }
  }
}

import SwiftUI

/// The chips above the memories, and what each opens.
struct MemoryTop: View {
  @Environment(GhostTheme.self) private var theme
  let model: MemoryTopModel
  let images: FrameImages
  let onOpenDay: (String) -> Void
  let onChanged: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      FlowRows(spacing: 6) {
        ForEach(MemoryTopModel.Part.allCases, id: \.self) { part in
          let on = model.open.contains(part)
          Button(part.rawValue) { Task { await model.toggle(part) } }
            .font(theme.font(.caption))
            .foregroundStyle(on ? theme.background : theme.accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(on ? theme.accent : theme.background)
            .overlay { Rectangle().stroke(theme.accentDim, lineWidth: 1) }
            .accessibilityAddTraits(on ? .isSelected : [])
        }
      }
      ForEach(MemoryTopModel.Part.allCases.filter { model.open.contains($0) }, id: \.self) { part in
        VStack(alignment: .leading, spacing: 8) {
          content(part)
          if let line = model.said[part] { small(line.hasPrefix(">") ? line : "! \(line)", line.hasPrefix(">") ? theme.accent : theme.warning) }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
      }
    }
  }

  private func small(_ words: String, _ colour: Color? = nil) -> some View {
    Text(words).font(theme.font(.caption)).foregroundStyle(colour ?? theme.textDim)
  }

  private func editor(_ text: Binding<String>, _ label: String) -> some View {
    TextEditor(text: text)
      .font(theme.font(.callout))
      .scrollContentBackground(.hidden)
      .frame(minHeight: 120)
      .padding(8)
      .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
      .accessibilityLabel(label)
  }

  @ViewBuilder
  private func content(_ part: MemoryTopModel.Part) -> some View {
    @Bindable var model = model
    let busy = model.working.contains(part)
    switch part {
    case .jot:
      small("A line for the journal. The box reads it and keeps a memory of what lasts.")
      editor($model.jot, "Note")
      GhostButton(title: busy ? "Sending…" : "Send it", wrapsTitle: true) { Task { await model.sendJot() } }
        .disabled(busy || model.jot.isBlank)
    case .about:
      small("Who I am, and the people in my life: names, who they are to me, what matters. The box makes memories from it, one per person, "
        + "and every chat starts from it.")
      if let about = model.about {
        editor($model.aboutText, "About me")
        if model.aboutText.count > MemoryTopModel.aboutLimit { small("\(model.aboutText.count) of 8,000 characters", theme.warning) }
        GhostButton(title: busy ? "Saving…" : "Save", wrapsTitle: true) { Task { if await model.saveAbout() { onChanged() } } }
          .disabled(!model.canSaveAbout)
        small(about.status)
      } else if busy {
        BoxAsking()
      }
    case .taste:
      if let taste = model.taste {
        if taste.likes.isEmpty {
          small(!taste.note.isEmpty ? taste.note : taste.summary.isEmpty ? "Nothing tagged yet." : taste.summary)
        } else {
          Text(taste.summary).font(theme.font(.callout))
          small("over \(taste.days) days with a camera out · \(taste.photos) photos", theme.accentDim)
          ForEach(taste.lines, id: \.self) { small($0) }
          if !taste.interests.isEmpty {
            small("places to your taste: " + taste.interests.prefix(6).map(\.name).joined(separator: " · "), theme.accent)
          }
        }
      } else if busy {
        BoxAsking()
      }
    case .near:
      near(busy)
    case .years:
      if busy { small("Composing from your history. The first time today takes a minute.") }
      if let years = model.years {
        if years.isEmpty { small("No history for this date yet.") }
        ForEach(years) { year($0) }
      }
    }
  }

  @ViewBuilder
  private func near(_ busy: Bool) -> some View {
    HStack(spacing: 8) {
      ForEach([5, 15, 40], id: \.self) { km in
        Button("\(km) km") { Task { await model.look(within: km) } }
          .font(theme.font(.caption))
          .foregroundStyle(km == model.km ? theme.background : theme.accent)
          .padding(.horizontal, 10)
          .padding(.vertical, 8)
          .background(km == model.km ? theme.accent : theme.background)
          .overlay { Rectangle().stroke(theme.accentDim, lineWidth: 1) }
          .disabled(busy)
      }
    }
    let now = Int64(Date().timeIntervalSince1970)
    switch model.fix {
    case .phone(let ts): small("around this iPhone's last trail point, \(DayWords.since(now - ts))")
    case .box(let ts): small("around the box's newest trail point, \(DayWords.since(now - ts))")
    case .none where !busy && model.said[.near] == nil: small("No position: with the location trail on (SYNC) the box can say what is around you.")
    case .none: EmptyView()
    }
    if busy { small("asking the box what is within \(model.km) km…") }
    if let near = model.near {
      if near.suggestions.isEmpty { small(near.note.isEmpty ? "Nothing within \(model.km) km that fits what you photograph." : near.note) }
      ForEach(Array(near.suggestions.enumerated()), id: \.offset) { _, spot in
        Text(spot.line).font(theme.font(.callout)).foregroundStyle(spot.beenThere == 0 ? theme.text : theme.textDim)
        small(spot.why)
      }
    }
  }

  private func year(_ y: YearAgo) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Button { onOpenDay(DayWords.shiftYears(DayWords.of(Date()), -y.yearsAgo)) } label: {
        HStack {
          Text("\(String(y.year)), \(y.yearsAgo == 1 ? "a year" : "\(y.yearsAgo) years") ago").font(theme.font(.callout))
          Spacer()
          Text("the day ›").font(theme.font(.caption))
        }
        .foregroundStyle(theme.accent)
        .frame(minHeight: 36)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      if !y.title.isBlank { small(y.title) }
      if !y.line.isBlank { small(y.line, theme.accentDim) }
      if !y.narrative.isBlank { Text(y.narrative).font(theme.font(.callout)) }
      if !y.places.isEmpty { small("⌖ " + y.places.joined(separator: " · ")) }
      if !y.photos.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          LazyHStack(spacing: 4) {
            ForEach(Array(y.photos.enumerated()), id: \.offset) { _, hash in
              FrameImageView(hash: hash, size: .thumb, images: images).frame(width: 84, height: 84)
            }
          }
        }
        .frame(height: 84)
      }
      ForEach(Array(y.notes.prefix(3).enumerated()), id: \.offset) { _, note in small("· \(note)") }
    }
    .padding(.vertical, 4)
  }
}

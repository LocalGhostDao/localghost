import SwiftUI

/// MEMORIES: what the box distilled and what the person wrote, by kind; a memory's page with
/// what it is linked to. Everything here is on the box and changed there.
struct MemoriesView: View {
  @Environment(GhostTheme.self) private var theme
  @State private var writing = false
  @State private var newTitle = ""
  @State private var newBody = ""
  let model: MemoriesModel
  let top: MemoryTopModel
  let images: FrameImages
  let onOpenDay: (String) -> Void

  var body: some View {
    GhostScreen {
      if let memory = model.open {
        MemoryPageView(model: model, memory: memory)
      } else {
        list
      }
    }
    .task { await model.refresh() }
  }

  private var list: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        TerminalSectionLabel(text: "Memories")
        Text("Indexed on the box, never leaves it.")
          .font(theme.font(.caption))
          .foregroundStyle(theme.textDim)
        MemoryTop(model: top, images: images, onOpenDay: onOpenDay) { Task { await model.refresh() } }

        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 8) {
            ForEach(MemoryKind.allCases, id: \.self) { kind in
              let count = model.count(kind)
              if kind == .all || count > 0 {
                Button("\(kind.label) \(count)") { model.chip = kind }
                  .font(theme.font(.caption))
                  .foregroundStyle(model.chip == kind ? theme.background : theme.accent)
                  .padding(.horizontal, 10)
                  .padding(.vertical, 6)
                  .background(model.chip == kind ? theme.accent : theme.surface)
                  .overlay { Rectangle().stroke(theme.accentDim, lineWidth: 1) }
              }
            }
          }
        }

        GhostTextField(label: "Filter", placeholder: "words in a memory", text: Bindable(model).filter)

        DisclosureGroup("Write a memory", isExpanded: $writing) {
          VStack(alignment: .leading, spacing: 10) {
            GhostTextField(label: "Title", placeholder: "what it is", text: $newTitle)
            TextEditor(text: $newBody)
              .font(theme.font(.callout))
              .scrollContentBackground(.hidden)
              .frame(minHeight: 100)
              .padding(8)
              .overlay { RoundedRectangle(cornerRadius: 12).stroke(theme.border, lineWidth: 1) }
            GhostButton(title: "Keep it", wrapsTitle: true) {
              Task {
                if await model.add(title: newTitle, body: newBody) {
                  newTitle = ""
                  newBody = ""
                  writing = false
                }
              }
            }
            .disabled(model.working)
          }
          .padding(.top, 8)
        }
        .font(theme.font(.callout))
        .tint(theme.accent)

        if let error = model.actionError { GhostErrorBanner(message: error) }

        switch model.load {
        case .loading:
          BoxAsking()
        case .failed(let why):
          GhostErrorBanner(message: why)
        case .loaded:
          if model.shown.isEmpty {
            Text(model.all.isEmpty
              ? "Nothing distilled yet. Finished conversations become memories within minutes."
              : "None of these match.")
              .font(theme.font(.callout))
              .foregroundStyle(theme.textDim)
          }
          ForEach(model.shown) { memory in
            Button { Task { await model.show(memory) } } label: { row(memory) }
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

  private func row(_ memory: BoxMemory) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .firstTextBaseline) {
        Text((memory.anchor ? "◆ " : "") + memory.title)
          .font(theme.font(.body, weight: .semibold))
          .foregroundStyle(memory.edited ? theme.text : theme.text.opacity(0.85))
          .multilineTextAlignment(.leading)
        Spacer()
        Text(memory.kind)
          .font(theme.font(.caption))
          .foregroundStyle(theme.accentDim)
      }
      if !memory.body.isEmpty {
        Text(memory.body)
          .font(theme.font(.callout))
          .foregroundStyle(theme.textDim)
          .lineLimit(3)
          .multilineTextAlignment(.leading)
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(theme.surface)
    .overlay { Rectangle().stroke(memory.anchor ? theme.accent : theme.border, lineWidth: 1) }
    .contentShape(Rectangle())
  }
}

/// One memory: the whole of it, rewrite it, mark it, delete it, and the memories it keeps
/// company with.
struct MemoryPageView: View {
  @Environment(GhostTheme.self) private var theme
  @State private var editing = false
  @State private var title = ""
  @State private var text = ""
  let model: MemoriesModel
  let memory: BoxMemory

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        Button("‹ memories") { model.close() }
          .font(theme.font(.caption))
          .foregroundStyle(theme.accent)

        if editing {
          GhostTextField(label: "Title", placeholder: "what it is", text: $title)
          TextEditor(text: $text)
            .font(theme.font(.callout))
            .scrollContentBackground(.hidden)
            .frame(minHeight: 160)
            .padding(8)
            .overlay { RoundedRectangle(cornerRadius: 12).stroke(theme.border, lineWidth: 1) }
          HStack(spacing: 10) {
            GhostButton(title: "Keep the edit", wrapsTitle: true) {
              Task { if await model.edit(title: title, body: text) { editing = false } }
            }
            GhostButton(title: "Cancel", wrapsTitle: true) { editing = false }
          }
          .disabled(model.working)
        } else {
          Text((memory.anchor ? "◆ " : "") + memory.title)
            .font(theme.font(.title3, weight: .semibold))
            .foregroundStyle(theme.text)
          Text(details)
            .font(theme.font(.caption))
            .foregroundStyle(theme.accentDim)
          Text(memory.body)
            .font(theme.font(.body))
            .foregroundStyle(memory.edited ? theme.text : theme.textDim)
            .textSelection(.enabled)
        }

        if let error = model.actionError { GhostErrorBanner(message: error) }

        if !editing {
          HStack(spacing: 10) {
            GhostButton(title: "Rewrite", wrapsTitle: true) {
              title = memory.title
              text = memory.body
              editing = true
            }
            GhostButton(title: memory.anchor ? "Lift the mark" : "Mark ◆", wrapsTitle: true) {
              Task { await model.toggleAnchor() }
            }
          }
          .disabled(model.working)
          Button(model.armedDelete ? "[ delete it for good? ]" : "delete") {
            Task { await model.tapDelete() }
          }
          .font(theme.font(.caption))
          .foregroundStyle(model.armedDelete ? theme.warning : theme.textDim)
          .disabled(model.working)
          .accessibilityIdentifier("memory.delete")
        }

        if !model.parts.isEmpty {
          TerminalSectionLabel(text: "Its parts").padding(.top, 8)
          ForEach(model.parts) { part in
            Button { Task { await model.show(part) } } label: {
              Text("› \(part.title)")
                .font(theme.font(.callout))
                .foregroundStyle(theme.accent)
                .multilineTextAlignment(.leading)
            }
          }
        }

        if !model.links.isEmpty {
          TerminalSectionLabel(text: "Linked to it").padding(.top, 8)
          ForEach(model.links) { link in
            Button { Task { await model.showLinked(link.id) } } label: {
              VStack(alignment: .leading, spacing: 2) {
                Text((link.anchor ? "◆ " : "") + link.title)
                  .font(theme.font(.callout))
                  .foregroundStyle(theme.accent)
                if !link.why.isEmpty {
                  Text(link.why).font(theme.font(.caption)).foregroundStyle(theme.textDim)
                }
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              .multilineTextAlignment(.leading)
            }
            .buttonStyle(.plain)
          }
        }
      }
      .padding(20)
      .frame(maxWidth: 700, alignment: .leading)
      .frame(maxWidth: .infinity)
    }
    .onChange(of: memory.id) { _, _ in editing = false }
  }

  private var details: String {
    var parts = [memory.kind]
    if memory.createdAt > 0 {
      parts.append(Date(timeIntervalSince1970: TimeInterval(memory.createdAt)).formatted(date: .abbreviated, time: .omitted))
    }
    if memory.edited { parts.append("written by you") }
    if memory.front { parts.append("on today's front page") }
    return parts.joined(separator: " · ")
  }
}

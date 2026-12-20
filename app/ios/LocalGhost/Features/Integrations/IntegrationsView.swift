import SwiftUI

/// INTEGRATIONS: what the box draws on beyond the person's own archive, each with its state and
/// its own page, then what it holds of a phone's calendar and contacts.
struct IntegrationsView: View {
  @Environment(GhostTheme.self) private var theme
  let model: SourcesModel
  let onOpen: (HomeLink) -> Void

  private let held: [(link: HomeLink, glyph: String, title: String, what: String)] = [
    (.calendar, "▤", "Calendar", "The events a phone sent the box: the next thirty days, and a search."),
    (.contacts, "☏", "Contacts", "The people a phone sent the box, starred first."),
    (.feeds, "≡", "News feeds", "The feeds the box pulls its news from: add, switch off, remove."),
  ]

  var body: some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          TerminalSectionLabel(text: "Integrations")
          switch model.load {
          case .loading:
            BoxAsking()
          case .failed(let why):
            GhostErrorBanner(message: why)
          case .loaded:
            if let job = model.running {
              Text("> fetching \(job.step) from the mirror… \(job.last)")
                .font(theme.font(.caption))
                .foregroundStyle(theme.accent)
            }
            ForEach(model.page?.sources ?? []) { source in
              row(glyph: "◈", title: source.name, what: source.line.isEmpty ? source.state : source.line,
                  state: source.state, well: source.isWell) {
                onOpen(.source(source.id))
              }
            }
          }
          TerminalSectionLabel(text: "Kept on the box").padding(.top, 8)
          ForEach(held, id: \.title) { item in
            row(glyph: item.glyph, title: item.title, what: item.what, state: nil, well: true) { onOpen(item.link) }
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
      while !Task.isCancelled, model.running != nil {
        try? await Task.sleep(for: .seconds(5))
        await model.refresh()
      }
    }
  }

  private func row(
    glyph: String, title: String, what: String, state: String?, well: Bool, action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack(alignment: .top, spacing: 12) {
        Text(glyph).font(theme.font(.title3)).foregroundStyle(theme.accent)
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            Text(title.uppercased()).font(theme.font(.body, weight: .semibold)).foregroundStyle(theme.text)
            Spacer()
            if let state, !state.isEmpty {
              Text(state.lowercased()).font(theme.font(.caption)).foregroundStyle(well ? theme.accent : theme.warning)
            }
          }
          Text(what).font(theme.font(.callout)).foregroundStyle(theme.textDim).multilineTextAlignment(.leading)
        }
        Text("›").foregroundStyle(theme.accent)
      }
      .padding(14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(theme.surface)
      .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

/// One source's page: its state, where it draws from, its screen, and the fetch that brings it.
struct SourceDetailView: View {
  @Environment(GhostTheme.self) private var theme
  @State private var confirming = false
  let model: SourcesModel
  let id: String
  let onOpen: (HomeLink) -> Void

  var body: some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          if let source = model.source(id) {
            TerminalSectionLabel(text: source.name)
            Text(source.state.lowercased())
              .font(theme.font(.callout))
              .foregroundStyle(source.isWell ? theme.accent : theme.warning)
            if !source.line.isEmpty {
              Text(source.line).font(theme.font(.body)).foregroundStyle(theme.text)
            }
            if !source.detail.isEmpty {
              Text(source.detail).font(theme.font(.callout)).foregroundStyle(theme.textDim)
            }
            if !source.from.isEmpty {
              TerminalSectionLabel(text: "Where it draws from").padding(.top, 6)
              ForEach(source.from, id: \.self) { place in
                HStack {
                  Text(place.name).foregroundStyle(theme.text)
                  Text(place.role).foregroundStyle(theme.textDim)
                  Spacer()
                  Text(place.state.lowercased()).foregroundStyle(theme.accentDim)
                }
                .font(theme.font(.caption))
              }
            }
            if let link = Self.screen(source.open) {
              GhostButton(title: "Open \(source.name)", wrapsTitle: true) { onOpen(link) }
                .padding(.top, 6)
            }
            if let error = model.actionError { GhostErrorBanner(message: error) }
            if !source.action.isEmpty, model.running == nil {
              GhostButton(title: source.label.isEmpty ? "Fetch from the mirror" : source.label, wrapsTitle: true) {
                confirming = true
              }
              .disabled(model.working)
            } else if let job = model.running {
              Text("> fetching \(job.step)… \(job.last)").font(theme.font(.caption)).foregroundStyle(theme.accent)
            }
          } else {
            BoxAsking()
          }
        }
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      .refreshable { await model.refresh() }
    }
    .task { if model.source(id) == nil { await model.refresh() } }
    .confirmationDialog("Fetch it from the mirror?", isPresented: $confirming, titleVisibility: .visible) {
      Button("Fetch") {
        if let source = model.source(id) { Task { await model.fetch(source) } }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("The box downloads it from the LocalGhost mirror and checks every byte against the signed manifest. It is the box's one way out to the internet after setup, opened only by this tap.")
    }
  }

  /// The phone screen a source opens, as the box names it.
  static func screen(_ name: String) -> HomeLink? {
    switch name.lowercased() {
    case "wikipedia", "wiki": .wikipedia
    case "news": .news
    case "feeds", "newsfeeds", "news_feeds": .feeds
    case "crypto", "prices", "rates": .crypto
    case "weather": .weather
    case "calendar": .calendar
    case "contacts": .contacts
    default: nil
    }
  }
}

/// The feeds the box pulls its news from: switch one off, remove one (two taps), add one.
struct NewsFeedsView: View {
  @Environment(GhostTheme.self) private var theme
  @State private var name = ""
  @State private var address = ""
  let model: NewsFeedsModel

  var body: some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          TerminalSectionLabel(text: "News feeds")
          if let error = model.actionError { GhostErrorBanner(message: error) }
          switch model.load {
          case .loading:
            BoxAsking()
          case .failed(let why):
            GhostErrorBanner(message: why)
          case .loaded:
            ForEach(model.feeds) { feed in
              feedRow(feed)
            }
          }
          TerminalSectionLabel(text: "Add a feed").padding(.top, 8)
          GhostTextField(label: "Name", placeholder: "what to call it", text: $name)
          GhostTextField(label: "Address", placeholder: "https://…", text: $address, keyboardType: .URL)
          GhostButton(title: "Add it", wrapsTitle: true) {
            Task {
              if await model.add(name: name, url: address) {
                name = ""
                address = ""
              }
            }
          }
          .disabled(model.working || address.isEmpty)
        }
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      .refreshable { await model.refresh() }
    }
    .task { await model.refresh() }
  }

  private func feedRow(_ feed: NewsFeed) -> some View {
    let armed = model.armedRemove == feed.id
    return VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(feed.name).font(theme.font(.body, weight: .semibold)).foregroundStyle(feed.enabled ? theme.text : theme.textDim)
        Spacer()
        Toggle("", isOn: Binding(get: { feed.enabled }, set: { _ in Task { await model.toggle(feed) } }))
          .labelsHidden()
          .tint(theme.accent)
          .disabled(model.working)
      }
      Text(feed.url).font(theme.font(.caption)).foregroundStyle(theme.textDim).lineLimit(1)
      HStack {
        Text(status(feed)).font(theme.font(.caption)).foregroundStyle(feed.failures > 0 ? theme.warning : theme.accentDim)
        Spacer()
        Button(armed ? "[ remove? ]" : "remove") { Task { await model.tapRemove(feed) } }
          .font(theme.font(.caption))
          .foregroundStyle(armed ? theme.warning : theme.textDim)
          .disabled(model.working)
      }
    }
    .padding(12)
    .background(theme.surface)
    .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
  }

  private func status(_ feed: NewsFeed) -> String {
    guard feed.lastFetch > 0 else { return "not fetched yet" }
    let when = Date(timeIntervalSince1970: TimeInterval(feed.lastFetch))
      .formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
    let state = feed.lastStatus.isEmpty ? "" : " · \(feed.lastStatus)"
    let failures = feed.failures > 0 ? " · \(feed.failures) failed" : ""
    return "\(when) · \(feed.lastItems) items\(state)\(failures)"
  }
}

/// The box's Wikipedia: a search, and an article whole. The question never leaves the box.
struct WikipediaView: View {
  @Environment(GhostTheme.self) private var theme
  let model: WikiModel

  var body: some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          if let article = model.article {
            Button("‹ results") { model.closeArticle() }
              .font(theme.font(.caption))
              .foregroundStyle(theme.accent)
            Text(article.title).font(theme.font(.title3, weight: .semibold)).foregroundStyle(theme.text)
            if !article.lead.isEmpty {
              Text(article.lead).font(theme.font(.callout)).foregroundStyle(theme.text)
            }
            Text(article.body).font(theme.font(.callout)).foregroundStyle(theme.textDim).textSelection(.enabled)
          } else {
            TerminalSectionLabel(text: "Wikipedia")
            Text(model.stateLine).font(theme.font(.caption)).foregroundStyle(theme.textDim)
            GhostTextField(label: "Search", placeholder: "a title, a place, a name", text: Bindable(model).search)
            switch model.load {
            case .loading:
              BoxAsking()
            case .failed(let why):
              GhostErrorBanner(message: why)
            case .loaded:
              if !model.search.isEmpty, model.answer?.hits.isEmpty ?? true {
                Text("Nothing by that name.").font(theme.font(.callout)).foregroundStyle(theme.textDim)
              }
              ForEach(model.answer?.hits ?? []) { hit in
                Button { Task { await model.open(hit) } } label: {
                  VStack(alignment: .leading, spacing: 4) {
                    Text(hit.title + (hit.disamb ? " (several)" : ""))
                      .font(theme.font(.body, weight: .semibold))
                      .foregroundStyle(theme.accent)
                    Text(hit.lead).font(theme.font(.callout)).foregroundStyle(theme.textDim).lineLimit(3)
                  }
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
              }
            }
          }
        }
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
    }
    .task(id: model.search) {
      if !model.search.isEmpty { try? await Task.sleep(for: .milliseconds(400)) }
      guard !Task.isCancelled else { return }
      await model.refresh()
    }
  }
}

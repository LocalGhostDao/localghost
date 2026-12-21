import SwiftUI

/// A frame's picture from the box, fetched when the cell comes on screen.
struct FrameImageView: View {
  @Environment(GhostTheme.self) private var theme
  let hash: String
  let size: FrameSize
  let images: FrameImages
  @State private var image: UIImage?

  var body: some View {
    ZStack {
      theme.surface
      if let image = image ?? images.cached(hash, size: size) {
        Image(uiImage: image)
          .resizable()
          .scaledToFill()
      }
    }
    .clipped()
    .task(id: hash) {
      if image == nil { image = await images.image(hash, size: size) }
    }
    .accessibilityHidden(true)
  }
}

/// GALLERY: what the box archived, newest first, three across; a tap opens the larger picture
/// with what the box made of it.
struct GalleryView: View {
  @Environment(GhostTheme.self) private var theme
  @State private var query = ""
  @Bindable var model: GalleryModel
  let images: FrameImages

  private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)

  var body: some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          TerminalSectionLabel(text: "Gallery")
            .padding(.horizontal, 20)
          GhostTextField(label: "Search", placeholder: "a place, a name, a tag", text: $query).padding(.horizontal, 20)
          if let note = model.note { GhostErrorBanner(message: note).padding(.horizontal, 20) }
          switch model.load {
          case .loading:
            BoxAsking().padding(.horizontal, 20)
          case .failed(let why):
            GhostErrorBanner(message: why).padding(.horizontal, 20)
          case .loaded:
            if model.found?.isEmpty ?? model.frames.isEmpty {
              Text(model.found == nil ? "Nothing archived yet. SYNC sends this iPhone's photos." : "Nothing found.")
                .font(theme.font(.callout))
                .foregroundStyle(theme.textDim)
                .padding(.horizontal, 20)
            }
            LazyVGrid(columns: columns, spacing: 2) {
              ForEach(model.found ?? model.frames) { frame in
                Button { model.viewing = frame } label: {
                  FrameImageView(hash: frame.hash, size: .thumb, images: images)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay(alignment: .bottomTrailing) {
                      if frame.isVideo {
                        Text("▶").font(theme.font(.caption)).foregroundStyle(theme.text).padding(4)
                      }
                    }
                }
                .buttonStyle(.plain)
                .task { if model.found == nil { await model.loadMore(after: frame) } }
                .accessibilityLabel(frame.name.isEmpty ? "Photo" : frame.name)
              }
            }
            if model.loadingMore { BoxAsking().padding(.horizontal, 20) }
          }
        }
        .padding(.vertical, 20)
      }
      .refreshable { await model.refresh() }
    }
    .task { if model.frames.isEmpty { await model.refresh() } }
    .task(id: query) { await model.search(query) }
    .sheet(item: $model.viewing) { frame in
      FrameViewer(frame: frame, images: images, model: model)
        .environment(theme)
        .preferredColorScheme(.dark)
    }
  }
}

/// One frame, larger, with its place, what the box saw in it and its tags. A clip plays from the
/// box as it is watched.
struct FrameViewer: View {
  @Environment(GhostTheme.self) private var theme
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.dismiss) private var dismiss
  @State private var newTag = ""
  let frame: BoxFrame
  let images: FrameImages
  let model: GalleryModel

  var body: some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 10) {
          Button("‹ gallery") { dismiss() }
            .font(theme.font(.caption))
            .foregroundStyle(theme.accent)
          if frame.isVideo {
            ClipPlayer(hash: frame.hash, client: images.client) {
              FrameImageView(hash: frame.hash, size: .preview, images: images).aspectRatio(contentMode: .fit)
            }
            .frame(maxWidth: .infinity, minHeight: 280)
          } else {
            FrameImageView(hash: frame.hash, size: .preview, images: images)
              .aspectRatio(contentMode: .fit)
              .frame(maxWidth: .infinity, minHeight: 240)
          }
          if frame.takenAt > 0 {
            Text(Date(timeIntervalSince1970: TimeInterval(frame.takenAt)).formatted(date: .long, time: .shortened))
              .font(theme.font(.caption))
              .foregroundStyle(theme.accentDim)
          }
          if !frame.name.isEmpty {
            Text(frame.name).font(theme.font(.body, weight: .semibold)).foregroundStyle(theme.text)
          }
          if !frame.place.isEmpty {
            Text("⌖ \(frame.place)").font(theme.font(.callout)).foregroundStyle(theme.textDim)
          }
          if !frame.description.isEmpty {
            Text(frame.description).font(theme.font(.callout)).foregroundStyle(theme.text)
          }
          TerminalSectionLabel(text: "Tags")
          FlowRows(spacing: 6) {
            ForEach(frame.tags, id: \.self) { tag in
              Button("\(tag) ✕") { Task { await model.tag(frame, tag, add: false) } }
                .font(theme.font(.caption))
                .foregroundStyle(theme.text)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
                .accessibilityLabel("Take off the tag \(tag)")
            }
          }
          GhostTextField(label: "Add a tag", placeholder: "beach", text: $newTag)
            .textInputAutocapitalization(.never)
            .onSubmit {
              let tag = newTag
              newTag = ""
              Task { await model.tag(frame, tag, add: true) }
            }
          Text("A tag you take off stays off: the box's model does not propose it again.")
            .font(theme.font(.caption))
            .foregroundStyle(theme.textDim)
          if let note = model.note { GhostErrorBanner(message: note) }
          if frame.isVideo {
            Text("A clip of \(Int(frame.duration.rounded())) s, played from the box and not kept here.")
              .font(theme.font(.caption))
              .foregroundStyle(theme.textDim)
          }
        }
        .padding(20)
      }
    }
    .overlay {
      // a sheet is above RootView's cover: the app switcher would show the photo
      if scenePhase != .active { AppPrivacyCover() }
    }
  }
}

/// One day as the box wrote it: the words, the photos it chose, and what the sheet counted.
struct DayView: View {
  @Environment(GhostTheme.self) private var theme
  let model: DayModel
  let images: FrameImages

  private let columns = Array(repeating: GridItem(.flexible(), spacing: 2), count: 3)

  var body: some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          TerminalSectionLabel(text: model.date)
          switch model.load {
          case .loading:
            BoxAsking()
          case .failed(let why):
            GhostErrorBanner(message: why)
          case .loaded:
            if let day = model.day {
              if !day.title.isEmpty {
                Text(day.title).font(theme.font(.title3, weight: .semibold)).foregroundStyle(theme.text)
              }
              if !day.counts.isEmpty {
                Text(day.counts).font(theme.font(.caption)).foregroundStyle(theme.accentDim)
              }
              if let places = day.facts?.places, !places.isEmpty {
                Text("⌖ " + places.joined(separator: " · ")).font(theme.font(.callout)).foregroundStyle(theme.textDim)
              }
              if let covers = day.facts?.covers, !covers.isEmpty {
                LazyVGrid(columns: columns, spacing: 2) {
                  ForEach(covers, id: \.self) { hash in
                    FrameImageView(hash: hash, size: .thumb, images: images)
                      .aspectRatio(1, contentMode: .fit)
                  }
                }
              }
              Text(day.summary).font(theme.font(.body)).foregroundStyle(theme.text).textSelection(.enabled)
              list("Your notes", day.facts?.notes)
              list("In the calendar", day.facts?.events)
              list("Birthdays", day.facts?.birthdays)
              list("Chats started", day.facts?.chats)
            } else {
              Text("The box has not written this day yet. It writes each one in the evening, after the check-in.")
                .font(theme.font(.callout))
                .foregroundStyle(theme.textDim)
            }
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
  private func list(_ title: String, _ items: [String]?) -> some View {
    if let items, !items.isEmpty {
      TerminalSectionLabel(text: title).padding(.top, 6)
      ForEach(Array(items.enumerated()), id: \.offset) { _, item in
        Text("· \(item)").font(theme.font(.callout)).foregroundStyle(theme.textDim)
      }
    }
  }
}

/// A day's page with its own model, made once for the date it is opened on.
struct DayScreen: View {
  @State private var model: DayModel
  let images: FrameImages

  init(date: String, images: FrameImages, client: @escaping @MainActor () throws -> any BoxRequesting) {
    _model = State(initialValue: DayModel(date: date, client: client))
    self.images = images
  }

  var body: some View {
    DayView(model: model, images: images)
  }
}

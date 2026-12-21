import SwiftUI

/// What the box's daemons said, newest first: a tap opens the whole of it (and sends "seen"),
/// an ask is answered here, ✕ then [ delete? ] deletes it on the box. The mute above is the box's.
struct NotificationsView: View {
  @Environment(GhostTheme.self) private var theme
  let model: NotificationsModel
  let background: BackgroundModel
  let onOpen: (NotificationLink) -> Void

  var body: some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          TerminalSectionLabel(text: "From the box")
          Text("The last week, newest first. A tap opens it. Nothing is pushed through a third party: this iPhone asks the box.")
            .font(theme.font(.caption))
            .foregroundStyle(theme.textDim)

          Toggle(isOn: Binding(get: { background.notify }, set: { on in Task { await background.setNotify(on) } })) {
            Text("Show them on this iPhone").font(theme.font(.callout))
          }
          .tint(theme.accent)
          .accessibilityIdentifier("notifications.onPhone")
          Text("iOS wakes the app now and then to ask the box what is new, as often as it decides, usually within the hour. It works while the session from the last unlock lasts (two days).")
            .font(theme.font(.caption))
            .foregroundStyle(theme.textDim)
          if let message = background.message { GhostErrorBanner(message: message) }

          muteSection

          if let error = model.actionError {
            GhostErrorBanner(message: error)
          }

          switch model.load {
          case .loading:
            Text("> asking the box...")
              .font(theme.font(.callout))
              .foregroundStyle(theme.textDim)
          case .failed(let why):
            GhostErrorBanner(message: why)
          case .loaded:
            if model.items.isEmpty {
              Text("Nothing yet. The daemons add items here: the evening check-in, a day a year ago, somewhere new near you that fits what you photograph, a service that went down.")
                .font(theme.font(.callout))
                .foregroundStyle(theme.textDim)
            }
            ForEach(model.items) { notification in
              row(notification)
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

  private var muteSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let mute = model.globalMute {
        Text(mute.isForever
          ? "Muted until you turn them back on. The background check sees a box that looks down."
          : "Muted until \(mute.until.formatted(date: .abbreviated, time: .shortened)).")
          .font(theme.font(.callout))
          .foregroundStyle(theme.warning)
        GhostButton(title: "Turn them back on", wrapsTitle: true) {
          Task { await model.unmuteAll() }
        }
        .disabled(model.working)
        .accessibilityIdentifier("notifications.unmute")
      } else {
        DisclosureGroup("Mute everything") {
          VStack(spacing: 10) {
            ForEach(MutePreset.allCases, id: \.self) { preset in
              GhostButton(title: preset.label, wrapsTitle: true) {
                Task { await model.muteAll(preset) }
              }
              .disabled(model.working)
              .accessibilityIdentifier("notifications.mute.\(preset.rawValue)")
            }
          }
          .padding(.top, 8)
        }
        .font(theme.font(.callout))
        .tint(theme.accent)
      }
    }
    .padding(14)
    .background(theme.surface)
    .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
  }

  private func row(_ notification: BoxNotification) -> some View {
    let open = model.expanded == notification.id
    let armed = model.armedDelete == notification.id
    return VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .firstTextBaseline) {
        Text(notification.source)
          .font(theme.font(.caption))
          .foregroundStyle(theme.accent)
        Spacer()
        if let ago = model.ago(notification) {
          Text(ago)
            .font(theme.font(.caption))
            .foregroundStyle(theme.textDim)
        }
        Button(armed ? "[ delete? ]" : "✕") {
          Task { await model.tapDelete(notification.id) }
        }
        .font(theme.font(.caption))
        .foregroundStyle(armed ? theme.warning : theme.textDim)
        .accessibilityLabel(armed ? "Delete it from the box" : "Delete")
        .accessibilityIdentifier("notifications.delete.\(notification.id)")
      }
      Button {
        Task { await model.toggle(notification.id) }
      } label: {
        VStack(alignment: .leading, spacing: 4) {
          Text(notification.title)
            .font(theme.font(.body, weight: .semibold))
            .foregroundStyle(notification.seen ? theme.textDim : theme.text)
          Text(notification.body)
            .font(theme.font(.callout))
            .foregroundStyle(theme.textDim)
            .lineLimit(open ? nil : 3)
            .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityIdentifier("notifications.open.\(notification.id)")

      if notification.isAsk {
        if notification.answer.isEmpty {
          ForEach(notification.options, id: \.self) { choice in
            GhostButton(title: choice, wrapsTitle: true) {
              Task { await model.answer(notification.id, with: choice) }
            }
            .disabled(model.working)
          }
        } else {
          Text("> answered: \(notification.answer)")
            .font(theme.font(.caption))
            .foregroundStyle(theme.accentDim)
        }
      }

      let place = NotificationLink.resolve(notification.link, service: notification.service, kind: notification.kind)
      if !place.words.isEmpty {
        Button(place.words) { onOpen(place) }
          .font(theme.font(.caption))
          .foregroundStyle(theme.accent)
          .frame(minHeight: 32)
      }
    }
    .padding(14)
    .background(theme.surface)
    .overlay {
      Rectangle().stroke(notification.seen ? theme.border : theme.accent, lineWidth: 1)
    }
  }
}

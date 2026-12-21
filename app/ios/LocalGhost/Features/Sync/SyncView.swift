import SwiftUI

/// SYNC: send the photo library to the box now. While the app is open and in front only.
struct SyncView: View {
  @Environment(GhostTheme.self) private var theme
  @Environment(\.scenePhase) private var scenePhase
  @State private var overLine = ""
  @State private var overArmed = false
  let model: PhotoSyncModel
  let data: DeviceDataModel
  let background: BackgroundModel
  let health: HealthModel
  let trail: TrailRecorder
  let client: @MainActor () throws -> any BoxRequesting
  let onPermissions: () -> Void

  var body: some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          TerminalSectionLabel(text: "Sync")
          Text("Your photos and videos go to your box exactly as shot, oldest first from where the box says this iPhone got to. The box says which ones it already has, and those are not sent again.")
            .font(theme.font(.callout))
            .foregroundStyle(theme.textDim)
          Text("A run started here stops when the app leaves the screen, and the next one carries on.")
            .font(theme.font(.caption))
            .foregroundStyle(theme.textDim)

          switch model.access {
          case .notAsked:
            GhostButton(title: "Allow the photo library", wrapsTitle: true) {
              Task { await model.askAccess() }
            }
          case .denied, .restricted:
            GhostErrorBanner(message: "LocalGhost may not read the photo library.")
            GhostButton(title: "Permissions", wrapsTitle: true, action: onPermissions)
          case .limited:
            Text("Only the photos you chose for LocalGhost are sent.")
              .font(theme.font(.caption))
              .foregroundStyle(theme.warning)
          case .all:
            EmptyView()
          }

          if model.access.canRead {
            if model.isRunning {
              GhostButton(title: "Stop", wrapsTitle: true) { model.stop() }
                .accessibilityIdentifier("sync.stop")
            } else {
              GhostButton(title: "Send new photos and videos", wrapsTitle: true) { model.start() }
                .accessibilityIdentifier("sync.start")
            }
          }

          status

          if model.access.canRead {
            Toggle(isOn: Binding(get: { background.sync }, set: { background.setSync($0) })) {
              Text("Also send them in the background").font(theme.font(.callout))
            }
            .tint(theme.accent)
            .accessibilityIdentifier("sync.background")
            Text("iOS runs it when the phone is idle, often overnight on charge, while the session from the last unlock lasts (two days).")
              .font(theme.font(.caption))
              .foregroundStyle(theme.textDim)
          }

          if model.access.canRead, !model.isRunning {
            Button(overArmed ? "[ yes, offer everything again ]" : "[ offer everything from the beginning ]") {
              let armed = overArmed
              overArmed.toggle()
              Task { overLine = await model.startOver(tapped: armed) }
            }
            .font(theme.font(.caption))
            .foregroundStyle(overArmed ? theme.warning : theme.accentDim)
            .frame(minHeight: 36)
            if !overLine.isEmpty { Text(overLine).font(theme.font(.caption)).foregroundStyle(theme.textDim) }
          }

          TerminalSectionLabel(text: "Calendar").padding(.top, 12)
          Text("A year back and a year ahead, replacing what the box held for that window from this iPhone. Read only: nothing is written to the calendar.")
            .font(theme.font(.caption))
            .foregroundStyle(theme.textDim)
          accessButton(data.calendarAccess, allow: { await data.askCalendar() }, send: { await data.sendCalendar() },
            sendTitle: "Send the calendar", what: "the calendar")
          if let line = data.calendarLine {
            Text(line).font(theme.font(.callout)).foregroundStyle(line.hasPrefix(">") ? theme.accent : theme.warning)
          }

          TerminalSectionLabel(text: "Contacts").padding(.top, 12)
          Text("Every contact, replacing this iPhone's on the box. Read only: nothing is written to the contacts.")
            .font(theme.font(.caption))
            .foregroundStyle(theme.textDim)
          accessButton(data.contactsAccess, allow: { await data.askContacts() }, send: { await data.sendContacts() },
            sendTitle: "Send the contacts", what: "the contacts")
          if let line = data.contactsLine {
            Text(line).font(theme.font(.callout)).foregroundStyle(line.hasPrefix(">") ? theme.accent : theme.warning)
          }

          TerminalSectionLabel(text: "Location trail").padding(.top, 12)
          Toggle(isOn: Binding(get: { trail.enabled }, set: { trail.setEnabled($0) })) {
            Text("Keep a trail of where this iPhone goes").font(theme.font(.callout))
          }
          .tint(theme.accent)
          .accessibilityIdentifier("sync.trail")
          Text("iOS wakes the app when the phone has moved about half a kilometre, and when it arrives at or leaves a place: coarse between stops, light on the battery. It needs location Always; with While Using it records only while the app is open. The points wait on this iPhone until the box has them, and go with the background check.")
            .font(theme.font(.caption))
            .foregroundStyle(theme.textDim)
          if trail.enabled {
            if trail.authorization != .authorizedAlways {
              Text("Location is not Always for LocalGhost: the trail has gaps while the app is closed.")
                .font(theme.font(.caption))
                .foregroundStyle(theme.warning)
            }
            GhostButton(title: "Send the trail now (\(trail.waiting) waiting)", wrapsTitle: true) {
              Task { await trail.send(client: client) }
            }
          }
          if let line = trail.line {
            Text(line).font(theme.font(.callout)).foregroundStyle(line.hasPrefix(">") ? theme.accent : theme.warning)
          }

          if health.available {
            TerminalSectionLabel(text: "Health").padding(.top, 12)
            Text("The last thirty days by day: steps, distance, active energy, floors, exercise, sleep and its stages, heart rate, resting heart rate, HRV, breathing, body fat. Read only. A day sent again is safe: the box keeps the higher count.")
              .font(theme.font(.caption))
              .foregroundStyle(theme.textDim)
            if health.needsAsking {
              GhostButton(title: "Allow Health", wrapsTitle: true) { Task { await health.ask() } }
            } else {
              GhostButton(title: "Send Health", wrapsTitle: true) { Task { await health.send() } }
                .disabled(health.working)
              Text("What LocalGhost may read is chosen in Settings › Health › Data Access & Devices.")
                .font(theme.font(.caption))
                .foregroundStyle(theme.textDim)
            }
            if let line = health.line {
              Text(line).font(theme.font(.callout)).foregroundStyle(line.hasPrefix(">") ? theme.accent : theme.warning)
            }
          }
        }
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
    }
    .task { await health.refresh() }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active {
        model.refreshAccess()
        data.refreshAccess()
      }
    }
  }

  @ViewBuilder
  private func accessButton(
    _ access: LibraryAccess, allow: @escaping () async -> Void, send: @escaping () async -> Void,
    sendTitle: String, what: String
  ) -> some View {
    switch access {
    case .notAsked:
      GhostButton(title: "Allow \(what)", wrapsTitle: true) { Task { await allow() } }
    case .denied, .restricted:
      GhostErrorBanner(message: "LocalGhost may not read \(what). Change it in the iPhone's Settings.")
      GhostButton(title: "Permissions", wrapsTitle: true, action: onPermissions)
    case .all, .limited:
      GhostButton(title: sendTitle, wrapsTitle: true) { Task { await send() } }
        .disabled(data.working)
    }
  }

  @ViewBuilder
  private var status: some View {
    let counts = "\(model.sent) sent · \(model.alreadyThere) already on the box"
      + (model.failed > 0 ? " · \(model.failed) not sent" : "")
    switch model.phase {
    case .idle:
      if let last = model.lastRun {
        Text("Last run \(last.formatted(.relative(presentation: .named))).")
          .font(theme.font(.caption)).foregroundStyle(theme.textDim)
      }
    case .running(let kind):
      Text("> sending \(kind == .photo ? "photos" : "videos")… \(counts)")
        .font(theme.font(.callout)).foregroundStyle(theme.accent)
    case .done:
      Text("> done · \(counts)").font(theme.font(.callout)).foregroundStyle(theme.accent)
    case .stopped(let why):
      Text("\(why) \(counts)").font(theme.font(.callout)).foregroundStyle(theme.warning)
    }
  }
}

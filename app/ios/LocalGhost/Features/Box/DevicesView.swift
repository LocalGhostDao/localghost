import SwiftUI

/// One enrolled phone as the box keeps it (`/v1/devices`).
nonisolated struct BoxDevice: Decodable, Sendable, Equatable, Identifiable {
  let id: String
  let name: String
  let model: String
  let thisDevice: Bool
  let updatedAt: Int64
  let photoTs: Int64
  let videoTs: Int64
  let frames: Int64

  private enum CodingKeys: String, CodingKey { case device, name, model, thisDevice, updatedAt, photoTs, videoTs, frames }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    id = try v.decode(String.self, forKey: .device)
    model = v.text(.model)
    thisDevice = v.flag(.thisDevice)
    let given = v.text(.name)
    name = !given.isEmpty ? given : !model.isEmpty ? model : thisDevice ? "this phone" : "phone \(id.prefix(6))"
    updatedAt = v.whole(.updatedAt)
    photoTs = v.whole(.photoTs)
    videoTs = v.whole(.videoTs)
    frames = v.whole(.frames)
  }
}

private nonisolated struct DeviceList: Decodable, Sendable {
  let devices: [BoxDevice]
  private enum CodingKeys: String, CodingKey { case devices }
  init(from decoder: Decoder) throws { devices = try decoder.container(keyedBy: CodingKeys.self).many(.devices) }
}

private nonisolated struct DeviceNameBody: Encodable, Sendable {
  let name: String
  let model = ""
  let device: String
}

extension BoxRequesting {
  func boxDevices() async throws -> [BoxDevice] {
    let list: DeviceList = try await getJSON("/v1/devices")
    return list.devices
  }

  func boxDeviceName(_ device: String, _ name: String) async throws -> Bool {
    let answer: BoxAck = try await postJSON("/v1/devices/name", body: DeviceNameBody(name: name, device: device))
    return answer.ok
  }
}

/// CODES. A PIN is changed or reset at the box, never from a phone: a coerced phone must not be
/// able to lock its owner out. What a phone can do is name the phones that share the archive.
struct CodesView: View {
  @Environment(GhostTheme.self) private var theme
  @State private var devices: [BoxDevice] = []
  @State private var load: BoxListLoad = .loading
  @State private var drafts: [String: String] = [:]
  @State private var saved: String?
  @State private var error = ""
  let client: @MainActor () throws -> any BoxRequesting

  var body: some View {
    GhostScreen {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 14) {
          TerminalSectionLabel(text: "Codes")
          words("Codes are managed at the box, not in the app. To change a code (keeps your data) run "
            + "`ghost.secd changepin-<slot>`; to reset one (wipes that slot and starts fresh) run "
            + "`ghost.secd resetup-<slot>`. Both work only over a local-network SSH session, so a phone, even "
            + "unlocked under coercion, cannot change or reset a code.")
          TerminalSectionLabel(text: "Devices").padding(.top, 8)
          words("Each device enrols separately and syncs on its own cursor. The box dedups by content, so the same "
            + "photo from two devices is one memory.")
          switch load {
          case .loading: BoxAsking()
          case .failed(let why): GhostErrorBanner(message: why)
          case .loaded:
            if devices.isEmpty { words("no devices listed") }
            ForEach(devices) { row($0) }
          }
          if !error.isEmpty { GhostErrorBanner(message: error) }
        }
        .foregroundStyle(theme.text)
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      .refreshable { await refresh() }
    }
    .task { await refresh() }
  }

  private func words(_ text: String) -> some View {
    Text(text).font(theme.font(.caption)).foregroundStyle(theme.textDim)
  }

  private func refresh() async {
    do {
      devices = try await client().boxDevices()
      load = .loaded
    } catch is CancellationError {
      return
    } catch {
      if devices.isEmpty { load = .failed("The box did not answer: it may be locked, or the session ended.") }
    }
  }

  private func row(_ device: BoxDevice) -> some View {
    let draft = drafts[device.id] ?? device.name
    let now = Int64(Date().timeIntervalSince1970)
    return VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(device.name).font(theme.font(.headline)).foregroundStyle(theme.accent)
        if device.thisDevice { words("[ this device ]") }
      }
      if !device.model.isEmpty, device.model != device.name { words(device.model) }
      words("id \(device.id.prefix(8)), from its certificate, not a serial number")
      words("\(device.frames) \(device.frames == 1 ? "frame" : "frames") archived from this phone · last sync "
        + (device.updatedAt > 0 ? DayWords.since(max(0, now - device.updatedAt)) : "never"))
      words("newest photo offered \(stamp(device.photoTs)) · newest video \(stamp(device.videoTs))")
      HStack(spacing: 10) {
        TextField("", text: Binding(get: { draft }, set: { drafts[device.id] = String($0.prefix(40)); saved = nil }))
          .font(theme.font(.callout))
          .autocorrectionDisabled()
          .padding(10)
          .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
          .accessibilityLabel("Name for \(device.name)")
        Button(saved == device.id ? "[ saved ]" : "[ name it ]") { Task { await rename(device, draft) } }
          .font(theme.font(.caption))
          .foregroundStyle(theme.accent)
          .frame(minHeight: 40)
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
  }

  private func stamp(_ seconds: Int64) -> String {
    seconds > 0
      ? Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(date: .abbreviated, time: .shortened) : "none yet"
  }

  private func rename(_ device: BoxDevice, _ name: String) async {
    error = ""
    let taken = (try? await client().boxDeviceName(device.id, name.trimmingCharacters(in: .whitespaces))) ?? false
    guard taken else {
      error = "The box did not take that name."
      return
    }
    saved = device.id
    await refresh()
  }
}

/// CONNECTORS. None is built on the box yet, and the screen says so rather than offering a
/// button that does nothing.
struct ConnectorsView: View {
  @Environment(GhostTheme.self) private var theme
  let onIntegrations: () -> Void

  var body: some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          TerminalSectionLabel(text: "Connectors")
          Text("No connector is built on the box yet.").font(theme.font(.callout))
          Text("The plan is Gmail, Google Drive and Google Calendar, read into your index. The box will hold the "
            + "credentials and do the syncing; this iPhone will only start the connection and never see the tokens.")
            .font(theme.font(.caption)).foregroundStyle(theme.textDim)
          Text("What feeds the box today is under INTEGRATIONS.")
            .font(theme.font(.caption)).foregroundStyle(theme.textDim)
          GhostButton(title: "Open integrations", action: onIntegrations)
        }
        .foregroundStyle(theme.text)
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
    }
  }
}

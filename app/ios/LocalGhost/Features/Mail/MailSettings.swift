import Foundation
import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
final class MailSettingsModel {
  private(set) var status: MailStatus?
  private(set) var failed = false
  private(set) var busy = false
  private(set) var result = ""
  private(set) var tokenArmed = false
  var address = ""
  var shared = true
  var relay = ""
  var boxID = ""
  var fromName = ""
  var checks = true

  @ObservationIgnored private let client: @MainActor () throws -> any BoxRequesting
  @ObservationIgnored private var filled = false

  init(client: @escaping @MainActor () throws -> any BoxRequesting) { self.client = client }

  func refresh() async {
    do {
      let answer = try await client().mailStatus()
      status = answer
      failed = false
      guard !filled else { return } // what is being typed is never written over
      filled = true
      let settings = answer.settings
      address = settings.address
      shared = settings.shared || settings.address.isEmpty
      relay = settings.relayUrl
      boxID = settings.relayBox
      fromName = settings.fromName
      checks = settings.dnsChecks
    } catch {
      failed = status == nil
    }
  }

  func save() async {
    let change = MailSettingsChange(
      address: address.trimmingCharacters(in: .whitespaces), shared: shared,
      relayUrl: relay.trimmingCharacters(in: .whitespaces), relayBox: boxID.trimmingCharacters(in: .whitespaces),
      fromName: fromName, dnsChecks: checks, newToken: nil
    )
    await send(change, done: shared
      ? "Kept on the box; the relay's line below is what LocalGhost needs."
      : "Kept on the box; the records below are for your domain's provider.")
  }

  func newToken() async {
    guard tokenArmed else {
      tokenArmed = true
      return
    }
    tokenArmed = false
    await send(MailSettingsChange(newToken: true), done: "A new token: paste the new line on the relay.")
  }

  func say(_ words: String) { result = words }

  private func send(_ change: MailSettingsChange, done: String) async {
    guard !busy else { return }
    busy = true
    defer { busy = false }
    do {
      try await client().mailSettings(change)
      result = done
      await refresh()
    } catch BoxChannelError.unexpected(400) {
      result = "The box refused that. The address is local@domain, the relay an https:// address, "
        + "the box id 3 to 32 lower case letters, digits and dashes."
    } catch {
      result = error.localizedDescription
    }
  }
}

/// MAIL's setup: the address, the relay, the records and the relay's line. The keys and the token
/// are the box's own; this page only shows what other people need.
struct MailSettingsView: View {
  @Environment(GhostTheme.self) private var theme
  @State private var model: MailSettingsModel

  init(client: @escaping @MainActor () throws -> any BoxRequesting) {
    _model = State(initialValue: MailSettingsModel(client: client))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      TerminalSectionLabel(text: "Mail set up")
      if let status = model.status {
        Text(status.settings.address.isEmpty ? "no address yet" : "the address is \(status.settings.address)")
          .font(theme.font(.callout))
        small(MailText.statusLine(
          ready: status.ready, lastPull: status.lastPull, lastOk: status.lastOk, lastErr: status.lastErr,
          queued: status.queued, now: Int64(Date().timeIntervalSince1970)
        ))
        if !status.warning.isEmpty { GhostErrorBanner(message: status.warning) }
        fields
        records(status)
        relayLine(status)
        small("the box never listens on the internet: the relay takes the mail in, seals it to the box's key and "
          + "keeps nothing readable; the token and the keys never leave the box")
      } else if model.failed {
        GhostErrorBanner(message: "The box did not answer: it may be locked, or the session ended.")
      } else {
        BoxAsking()
      }
    }
    .task { await model.refresh() }
  }

  private func small(_ words: String) -> some View {
    Text(words).font(theme.font(.caption)).foregroundStyle(theme.textDim)
  }

  @ViewBuilder
  private var fields: some View {
    @Bindable var model = model
    GhostTextField(
      label: "Address", placeholder: model.shared ? "vlad@ghost.localghost.ai" : "agent@ghost.example.org",
      text: $model.address, keyboardType: .emailAddress
    )
    Toggle(isOn: $model.shared) {
      Text("On LocalGhost's shared domain").font(theme.font(.callout))
      small(model.shared ? "a sender learns nothing about you; LocalGhost publishes the box's keys"
        : "your own domain: its zone must hold nothing of the box")
    }
    .tint(theme.accentDim)
    GhostTextField(label: "Relay", placeholder: "https://mx.localghost.ai", text: $model.relay, keyboardType: .URL)
    GhostTextField(label: "Box id", placeholder: "letters, digits, dashes", text: $model.boxID)
    GhostTextField(label: "Name mail leaves under", placeholder: "optional", text: $model.fromName)
    Toggle(isOn: $model.checks) {
      Text("Look domains up").font(theme.font(.callout))
      small("SPF, DKIM and DMARC need DNS; off, the verdicts read \"not checked\"")
    }
    .tint(theme.accentDim)
    GhostButton(title: model.busy ? "Saving…" : "Save") { Task { await model.save() } }
      .disabled(model.busy)
    if !model.result.isEmpty { small(model.result) }
  }

  private func copy(_ text: String, _ label: String) {
    UIPasteboard.general.string = text
    model.say("\(label) copied")
  }

  @ViewBuilder
  private func records(_ status: MailStatus) -> some View {
    if !status.dns.isEmpty {
      TerminalSectionLabel(text: status.settings.shared ? "The box's keys in DNS" : "DNS records to paste")
      small(status.settings.shared
        ? "LocalGhost publishes these under \(status.settings.domain) from the relay's line; shown so you can check them"
        : "at \(status.settings.domain)'s provider")
      ForEach(status.dns, id: \.self) { record in
        copyBlock("\(record.type)  \(record.name)", record.value, "\(record.why) · tap to copy the value") {
          copy(record.value, "\(record.type) \(record.name)")
        }
      }
    }
  }

  @ViewBuilder
  private func relayLine(_ status: MailStatus) -> some View {
    if !status.enrolLine.isEmpty {
      TerminalSectionLabel(text: "The relay's line")
      copyBlock("", status.enrolLine, "add it to /etc/ghost-mail/boxes.conf on the relay · tap to copy") {
        copy(status.enrolLine, "the relay's line")
      }
      GhostButton(title: model.tokenArmed ? "New token, sure" : "New token") { Task { await model.newToken() } }
      if model.tokenArmed {
        Text("A new token makes the old line on the relay wrong until it is replaced.")
          .font(theme.font(.caption)).foregroundStyle(theme.warning)
      }
    }
  }

  private func copyBlock(_ head: String, _ value: String, _ foot: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 4) {
        if !head.isEmpty { Text(head).font(theme.font(.caption)) }
        Text(value).font(theme.font(.caption2)).foregroundStyle(theme.textDim).lineLimit(4)
        Text(foot).font(theme.font(.caption2)).foregroundStyle(theme.accentDim)
      }
      .multilineTextAlignment(.leading)
      .padding(10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

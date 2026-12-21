import Foundation

nonisolated struct MailSettings: Decodable, Sendable, Equatable {
  let address: String
  let domain: String
  let shared: Bool
  let relayUrl: String
  let relayBox: String
  let relayHost: String
  let fromName: String
  let dnsChecks: Bool

  private enum CodingKeys: String, CodingKey { case address, domain, shared, relayUrl, relayBox, relayHost, fromName, dnsChecks }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    address = v.text(.address)
    domain = v.text(.domain)
    shared = v.flag(.shared)
    relayUrl = v.text(.relayUrl)
    relayBox = v.text(.relayBox)
    relayHost = v.text(.relayHost)
    fromName = v.text(.fromName)
    dnsChecks = v.flag(.dnsChecks, or: true)
  }
}

nonisolated struct MailRecord: Decodable, Sendable, Equatable, Hashable {
  let name: String
  let type: String
  let value: String
  let why: String

  private enum CodingKeys: String, CodingKey { case name, type, value, why }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    name = v.text(.name)
    type = v.text(.type)
    value = v.text(.value)
    why = v.text(.why)
  }
}

/// `/v1/mail/status`: the settings, how the pulls go, and what the relay and the domain need.
nonisolated struct MailStatus: Decodable, Sendable {
  let settings: MailSettings
  let ready: Bool
  let lastPull: Int64
  let lastOk: Int64
  let lastErr: String
  let queued: Int
  let dns: [MailRecord]
  let enrolLine: String
  let warning: String

  private enum Outer: String, CodingKey { case settings, status, dns, enrolLine, warning }
  private enum Inner: String, CodingKey { case ready, lastPull, lastOk, lastErr, queuedOnRelay }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: Outer.self)
    settings = try v.decode(MailSettings.self, forKey: .settings)
    dns = v.many(.dns)
    enrolLine = v.text(.enrolLine)
    warning = v.text(.warning)
    let status = try? v.nestedContainer(keyedBy: Inner.self, forKey: .status)
    ready = status?.flag(.ready) ?? false
    lastPull = status?.whole(.lastPull) ?? 0
    lastOk = status?.whole(.lastOk) ?? 0
    lastErr = status?.text(.lastErr) ?? ""
    queued = status?.count(.queuedOnRelay) ?? 0
  }
}

/// What is given is set; nil leaves a field as it is.
nonisolated struct MailSettingsChange: Encodable, Sendable {
  var address: String?
  var shared: Bool?
  var relayUrl: String?
  var relayBox: String?
  var fromName: String?
  var dnsChecks: Bool?
  var newToken: Bool?
}

extension BoxRequesting {
  func mailStatus() async throws -> MailStatus { try await getJSON("/v1/mail/status") }

  func mailSettings(_ change: MailSettingsChange) async throws {
    let _: BoxTaken = try await postJSON("/v1/mail/settings", body: change)
  }
}

import SwiftUI
import UIKit

/// What this copy of the app says it was built from. The commit is stamped by the build
/// (LG_SOURCE_COMMIT, README: Releasing); a build made without it says so.
nonisolated struct AppBuildClaims: Sendable, Equatable {
  static let repo = "https://github.com/LocalGhostDao/localghost"
  let version: String
  let build: String
  let bundleID: String
  /// Forty hex digits, or "".
  let commit: String
  /// The tree had changes that are in no commit.
  let dirty: Bool

  init(info: [String: Any], bundleID: String) {
    version = info["CFBundleShortVersionString"] as? String ?? ""
    build = info["CFBundleVersion"] as? String ?? ""
    self.bundleID = bundleID
    let stamp = info["LGSourceCommit"] as? String ?? ""
    dirty = stamp.hasSuffix("-dirty")
    let hash = dirty ? String(stamp.dropLast(6)) : stamp
    commit = hash.count == 40 && hash.allSatisfy(\.isHexDigit) ? hash : ""
  }

  var source: URL? { commit.isEmpty ? nil : URL(string: "\(Self.repo)/tree/\(commit)/app/ios") }
}

/// VERIFY. On Android a rebuilt APK can be compared byte for byte with the one on the phone.
/// Apple encrypts and re-signs what the App Store hands out, so the same check cannot be made
/// here; the screen says what can be checked and what cannot.
struct VerifyView: View {
  @Environment(GhostTheme.self) private var theme
  @Environment(\.openURL) private var openURL
  @State private var copied = ""
  private let claims = AppBuildClaims(info: Bundle.main.infoDictionary ?? [:], bundleID: Bundle.main.bundleIdentifier ?? "")
  let onBack: () -> Void

  var body: some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          Button("‹ settings", action: onBack)
            .font(theme.font(.callout)).foregroundStyle(theme.accent).frame(minHeight: 32)
          TerminalSectionLabel(text: "Verify this build")
          small("This app is open source. Below is what this copy says about itself, and how to check as much of it "
            + "as iOS allows.")
          TerminalSectionLabel(text: "What this build claims")
          field("version", "\(claims.version) (\(claims.build))")
          field("bundle id", claims.bundleID)
          field("source commit", claims.commit.isEmpty ? "not stamped: a build made in Xcode without one" : claims.commit)
          if claims.dirty { small("built with changes that are in no commit, so it does NOT match the commit", theme.warning) }
          if let source = claims.source { GhostButton(title: "Source at this commit", wrapsTitle: true) { openURL(source) } }
          GhostButton(title: "Our PGP public key", wrapsTitle: true) {
            if let url = URL(string: "https://www.localghost.ai/.well-known/pgp-key.asc") { openURL(url) }
          }
          TerminalSectionLabel(text: "What you can check").padding(.top, 8)
          small("Read the source, and build and run it yourself with Xcode. An app you built is one you need trust nobody for:")
          command("git clone \(AppBuildClaims.repo)\ncd localghost\ngit checkout \(claims.commit.isEmpty ? "main" : claims.commit)\n"
            + "open app/ios/LocalGhost.xcodeproj")
          small("The box's own release is a different matter: its files are listed in a signed manifest, and the box checks "
            + "them before it puts one on (SETTINGS › The server).")
          TerminalSectionLabel(text: "What you cannot").padding(.top, 8)
          small("Apple encrypts and signs again every app the App Store or TestFlight hands out, so a copy taken off an "
            + "iPhone cannot be compared byte for byte with one you built, the way the Android app can.")
          if !copied.isEmpty { small("\(copied) copied", theme.accent) }
          small("The only cloud is you. Trust is not asked for. It is checked.", theme.accentDim)
        }
        .foregroundStyle(theme.text)
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
    }
  }

  private func small(_ words: String, _ colour: Color? = nil) -> some View {
    Text(words).font(theme.font(.caption)).foregroundStyle(colour ?? theme.textDim)
  }

  private func copy(_ text: String, _ label: String) {
    UIPasteboard.general.string = text
    copied = label
  }

  private func field(_ label: String, _ value: String) -> some View {
    Button { copy(value, label) } label: {
      VStack(alignment: .leading, spacing: 2) {
        small(label, theme.accentDim)
        Text(value).font(theme.font(.callout)).multilineTextAlignment(.leading)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  private func command(_ text: String) -> some View {
    Button { copy(text, "command") } label: {
      ScrollView(.horizontal, showsIndicators: false) {
        Text(text).font(theme.font(.caption)).foregroundStyle(theme.accent).multilineTextAlignment(.leading)
      }
      .padding(12)
      .background(theme.surface)
    }
    .buttonStyle(.plain)
  }
}

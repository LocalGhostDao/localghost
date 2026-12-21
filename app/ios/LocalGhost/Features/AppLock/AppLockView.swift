import SwiftUI

/// The gate itself. Usually seen only for a moment: it asks iOS as soon as it is on screen, and
/// its button is the retry after a cancel.
struct AppLockView: View {
  @Environment(GhostTheme.self) private var theme
  @Environment(\.scenePhase) private var scenePhase
  let model: AppLockModel

  var body: some View {
    TerminalStateView(
      heading: model.state == .checking ? "CHECKING IT IS YOU" : "LOCKED",
      message: model.message
        ?? "LocalGhost opens with \(model.methodName). Nothing is shown until iOS says it is you.",
      warning: model.message != nil
    ) {
      GhostButton(title: "Unlock") {
        Task { await model.unlock() }
      }
      .disabled(model.state != .locked)
      .accessibilityIdentifier("applock.unlock")
    }
    .task {
      if scenePhase == .active { await model.promptIfDue() }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { Task { await model.promptIfDue() } }
    }
  }
}

/// Covers the app while it is not in front, so the app switcher's picture shows nothing of it.
struct AppPrivacyCover: View {
  @Environment(GhostTheme.self) private var theme

  var body: some View {
    ZStack {
      theme.background.ignoresSafeArea()
      GhostMark()
    }
    .accessibilityHidden(true)
  }
}

private struct HiddenFromSwitcher: ViewModifier {
  @Environment(\.scenePhase) private var scenePhase

  func body(content: Content) -> some View {
    content.overlay {
      if scenePhase != .active { AppPrivacyCover() }
    }
  }
}

extension View {
  /// For every sheet and full-screen cover: they are above RootView's own cover, so without this
  /// the app switcher shows what is on them.
  func hiddenFromSwitcher() -> some View { modifier(HiddenFromSwitcher()) }
}

import SwiftUI

/// Enrolled: the PIN, the box opening step by step, then what it runs.
struct BoxView: View {
  @Environment(GhostTheme.self) private var theme
  @State private var confirmingForget = false
  @State private var forgetError: String?

  let model: BoxModel
  let onForgotten: () -> Void

  static let forgetWords = "This iPhone's device key, its certificate and the session are deleted from this iPhone. "
    + "The box still lists this iPhone until it is retired there; enrolling again takes a new QR from the box."

  var body: some View {
    Group {
      if model.screen == .open {
        AppShellView(
          boxModel: model,
          preferences: theme.preferences,
          onLock: { model.lock() },
          onForgotten: onForgotten
        )
      } else {
        accessView
      }
    }
    .toolbar(.hidden, for: .navigationBar)
    .task {
      await model.start()
    }
  }

  private var accessView: some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          switch model.screen {
          case .unlock:
            unlockSection
          case .opening:
            openingSection
          case .open:
            EmptyView()
          }

          if let message = forgetError ?? model.errorMessage {
            GhostErrorBanner(message: message)
              .accessibilityIdentifier("box.error")
              .padding(.top, 18)
          }

          if let note = model.keyNote {
            Text("> \(note)")
              .font(theme.font(.caption))
              .foregroundStyle(theme.accentDim)
              .padding(.top, 18)
          }

          if model.screen != .opening {
            GhostButton(title: "Forget this box") {
              confirmingForget = true
            }
            .accessibilityIdentifier("box.forget")
            .padding(.top, 40)
          }
        }
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 28)
      }
      .scrollDismissesKeyboard(.interactively)
    }
    .confirmationDialog("Forget this box?", isPresented: $confirmingForget, titleVisibility: .visible) {
      Button("Forget this box", role: .destructive) {
        Task {
          do {
            try await model.forget()
            onForgotten()
          } catch {
            // the model says why, and what to do next (its errorMessage, shown below). A line
            // kept here stayed over every later one, a wrong PIN's included.
            forgetError = nil
          }
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(Self.forgetWords)
    }
  }

  private var unlockSection: some View {
    VStack(alignment: .leading, spacing: 0) {
      TerminalSectionLabel(text: "Open your box")

      Text("The PIN goes to the box and nowhere else; this iPhone does not keep it.")
        .font(theme.font(.body))
        .foregroundStyle(theme.textDim)
        .padding(.top, 14)

      VStack(alignment: .leading, spacing: 8) {
        Text("PIN")
          .font(theme.font(.caption))
          .foregroundStyle(theme.accentDim)
        SecureField("", text: Bindable(model).pin, prompt: Text("your PIN").foregroundStyle(theme.textDim))
          .font(theme.font(.title3))
          .foregroundStyle(theme.text)
          .tint(theme.accent)
          .keyboardType(.numberPad)
          .textContentType(.password)
          .padding(.horizontal, 16)
          .frame(minHeight: 58)
          .overlay {
            RoundedRectangle(cornerRadius: 12).stroke(theme.border, lineWidth: 1)
          }
          .accessibilityIdentifier("box.pin")
      }
      .padding(.top, 28)

      GhostButton(title: "Open the box") {
        Task { await model.unlock() }
      }
      .disabled(!model.canUnlock)
      .accessibilityIdentifier("box.unlock")
      .padding(.top, 24)
    }
  }

  private var openingSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      TerminalSectionLabel(text: "The box is opening")

      if model.steps.isEmpty {
        Text("> asking the box...")
          .font(theme.font(.callout))
          .foregroundStyle(theme.textDim)
      }
      ForEach(model.steps) { step in
        HStack {
          Text("> \(step.words)")
            .foregroundStyle(step.state == "PENDING" ? theme.textDim : theme.text)
          Spacer()
          Text(step.mark)
            .foregroundStyle(step.state == "ERRORED" ? theme.warning : theme.accent)
        }
        .font(theme.font(.callout))
      }
    }
  }

}

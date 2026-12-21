import SwiftUI

struct WorkAccountView: View {
  @Environment(GhostTheme.self) private var theme
  @State private var model: WorkAccountModel

  init(_ account: WorkAccount, client: @escaping @MainActor () throws -> any BoxRequesting) {
    _model = State(initialValue: WorkAccountModel(account, client: client))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      small(model.state?.line(model.account, now: Int64(Date().timeIntervalSince1970)) ?? (model.asked ? "The box did not answer." : "asking the box…"))
      GhostTextField(label: "Your name there", placeholder: model.account.hint, text: $model.user)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
      if model.account == .anchor {
        VStack(alignment: .leading, spacing: 8) {
          Text("AN INVITE CODE (OPTIONAL)").font(theme.font(.caption)).foregroundStyle(theme.accentDim)
          SecureField("", text: $model.key, prompt: Text(model.state?.hasKey == true ? "a new one; the box keeps the key it has" : "inv_…, for what you decided")
            .foregroundStyle(theme.textDim))
            .font(theme.font(.callout))
            .textInputAutocapitalization(.never)
            .padding(14)
            .overlay { RoundedRectangle(cornerRadius: 12).stroke(theme.border, lineWidth: 1) }
            .accessibilityLabel("Invite code")
        }
      }
      GhostButton(title: model.busy ? "Reading…" : model.linked && !model.changed ? "Read it now" : "Link", wrapsTitle: true) {
        Task { await model.go() }
      }
      .disabled(model.busy || !(model.linked || model.changed))
      if model.linked {
        GhostButton(title: model.armed ? "Yes, unlink" : "Unlink", wrapsTitle: true) { Task { await model.unlink() } }.disabled(model.busy)
        if model.armed { small(model.account.unlink, theme.warning) }
      }
      if !model.result.isEmpty { small(model.result, theme.accent) }
      small(model.account.what)
    }
    .task { await model.load() }
  }

  private func small(_ words: String, _ colour: Color? = nil) -> some View {
    Text(words).font(theme.font(.caption)).foregroundStyle(colour ?? theme.textDim).fixedSize(horizontal: false, vertical: true)
  }
}

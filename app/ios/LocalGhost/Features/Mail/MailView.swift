import SwiftUI
import UniformTypeIdentifiers

/// An attachment on its way to a place the person picks. The app never opens one.
nonisolated struct MailFile: FileDocument {
  static let readableContentTypes: [UTType] = [.data]
  let data: Data

  init(data: Data) { self.data = data }
  init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
  func fileWrapper(configuration _: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

/// MAIL, the box's own address: the list, one message, the composer. A message's text is shown as
/// text, never rendered: no image loads, no link opens on its own.
struct MailView: View {
  @Environment(GhostTheme.self) private var theme
  @State private var model: MailModel
  @State private var search = ""
  @State private var verdictsOpen = false
  @State private var saving: MailFile?
  @State private var savingName = ""
  @State private var settingUp = false
  private let client: @MainActor () throws -> any BoxRequesting

  /// The message a notification was about, or 0 for the list.
  private let opening: Int64

  init(open: Int64 = 0, client: @escaping @MainActor () throws -> any BoxRequesting) {
    self.client = client
    opening = open
    _model = State(initialValue: MailModel(client: client))
  }

  private var page: String {
    if settingUp { return "setup" }
    return model.draft != nil ? "draft" : model.openID.map { "m\($0)" } ?? "list"
  }

  var body: some View {
    GhostScreen {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          if settingUp {
            link("‹ mail") { settingUp = false }
            MailSettingsView(client: client)
          } else if model.draft != nil {
            composer
          } else if model.openID != nil {
            messagePage
          } else {
            list
          }
        }
        .foregroundStyle(theme.text)
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      .id(page)
      .scrollDismissesKeyboard(.interactively)
      .refreshable { if model.openID == nil { await model.refresh() } }
    }
    .task {
      if opening > 0, model.openID == nil { await model.open(opening) }
      await model.refresh()
    }
    .task(id: model.onItsWay) {
      while model.onItsWay, !Task.isCancelled {
        try? await Task.sleep(for: .seconds(4))
        if !Task.isCancelled { await model.refresh() }
      }
    }
    .fileExporter(
      isPresented: Binding(get: { saving != nil }, set: { if !$0 { saving = nil } }),
      document: saving, contentType: .data, defaultFilename: savingName
    ) { _ in saving = nil }
  }

  private func small(_ words: String) -> some View {
    Text(words).font(theme.font(.caption)).foregroundStyle(theme.textDim)
  }

  private func link(_ words: String, action: @escaping () -> Void) -> some View {
    Button(words, action: action)
      .font(theme.font(.callout))
      .foregroundStyle(theme.accent)
      .frame(minHeight: 32)
  }

  private func block(_ edge: Color? = nil, @ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 5, content: content)
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay { Rectangle().stroke(edge ?? theme.border, lineWidth: 1) }
      .contentShape(Rectangle())
  }

  // MARK: The list

  @ViewBuilder
  private var list: some View {
    HStack {
      TerminalSectionLabel(text: "Mail")
      Spacer()
      link("set up") { settingUp = true }
      link("new ›") { model.compose() }.padding(.leading, 12).accessibilityIdentifier("mail.new")
    }
    FlowRows(spacing: 8) {
      ForEach(MailText.folders, id: \.0) { folder in
        let on = folder.0 == model.folder
        Button(folder.1) { Task { await model.show(folder: folder.0) } }
          .font(theme.font(.caption))
          .foregroundStyle(on ? theme.accent : theme.textDim)
          .padding(.horizontal, 10)
          .padding(.vertical, 8)
          .overlay { Rectangle().stroke(on ? theme.accent : theme.border, lineWidth: 1) }
          .accessibilityAddTraits(on ? .isSelected : [])
      }
    }
    HStack(spacing: 10) {
      TextField("", text: $search, prompt: Text("sender, subject, text").foregroundStyle(theme.textDim))
        .font(theme.font(.callout))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .submitLabel(.search)
        .onSubmit { Task { await model.find(search) } }
        .padding(10)
        .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
      if !model.query.isEmpty, search == model.query {
        link("clear") { search = ""; Task { await model.find("") } }
      } else {
        link("find") { Task { await model.find(search) } }
      }
    }
    if let counts = model.counts {
      small(MailText.counts(inbox: counts.inbox, unseen: counts.unseen, sent: counts.sent, waiting: counts.waiting))
    }
    switch model.load {
    case .loading: BoxAsking()
    case .failed(let why): GhostErrorBanner(message: why)
    case .loaded:
      if model.rows.isEmpty { small(MailText.empty(folder: model.folder, query: model.query)) }
      ForEach(model.rows) { row($0) }
      if model.hasMore {
        link(model.loadingMore ? "reading…" : "older ›") { Task { await model.more() } }
      }
    }
  }

  private func row(_ row: MailRow) -> some View {
    Button { verdictsOpen = false; Task { await model.open(row.id) } } label: {
      block(row.unread ? theme.accentDim : nil) {
        HStack(alignment: .firstTextBaseline) {
          Text(MailText.who(row)).font(theme.font(.callout)).foregroundStyle(row.unread ? theme.accent : theme.text)
          Spacer()
          small(MailText.whenShort(row.at, now: Int64(Date().timeIntervalSince1970)))
        }
        .lineLimit(1)
        Text(MailText.subject(row.subject)).font(theme.font(.callout)).lineLimit(1)
        small(MailText.second(row)).lineLimit(2)
        let marks = MailText.marks(row)
        if !marks.isEmpty {
          Text(marks).font(theme.font(.caption2)).foregroundStyle(row.spam == "high" ? theme.warning : theme.accentDim)
        }
      }
      .multilineTextAlignment(.leading)
    }
    .buttonStyle(.plain)
  }

  // MARK: One message

  @ViewBuilder
  private var messagePage: some View {
    link("‹ mail") { Task { await model.close() } }
    if let message = model.message {
      head(message.row)
      if message.row.incoming {
        verdicts(message.verdicts)
        ShadowAbout(about: "mail:\(message.row.id)", client: client)
      }
      block {
        Text(message.body.isBlank ? "(no text)" : message.body)
          .font(theme.font(.callout))
          .textSelection(.enabled)
        if message.bodyKind == "html-reduced" { small("the message was HTML; this is its text, nothing loaded") }
      }
      if !message.attachments.isEmpty { attachments(message.attachments) }
      actions(message.row)
      let others = message.thread.filter { $0.id != message.row.id }
      if !others.isEmpty {
        TerminalSectionLabel(text: "The thread")
        ForEach(others) { row($0) }
      }
      small("size \(MailText.bytes(message.rawSize)) · the sealed original stays on the box")
    } else if model.messageFailed {
      small("This message is gone, or the box did not answer.")
    } else {
      BoxAsking()
    }
  }

  private func head(_ row: MailRow) -> some View {
    block {
      Text(MailText.subject(row.subject)).font(theme.font(.headline)).textSelection(.enabled)
      Group {
        if row.incoming, !row.fromName.isBlank {
          Text(verbatim: "from \(row.fromName) <\(row.from)>")
        } else {
          Text(verbatim: "from \(row.from.isBlank ? "an unreadable sender" : row.from)")
        }
      }
      .font(theme.font(.callout))
      .textSelection(.enabled)
      if !row.to.isEmpty { small("to " + row.to.joined(separator: ", ")) }
      if !row.cc.isEmpty { small("cc " + row.cc.joined(separator: ", ")) }
      if !row.replyTo.isBlank, row.replyTo != row.from {
        Text(verbatim: "replies go to \(row.replyTo)").font(theme.font(.caption)).foregroundStyle(theme.warning)
      }
      small(MailText.whenLong(row.sentAt > 0 ? row.sentAt : row.receivedAt))
      if !row.incoming {
        Text(MailText.second(row)).font(theme.font(.caption))
          .foregroundStyle(["bounced", "failed"].contains(row.state) ? theme.warning : theme.textDim)
      }
    }
  }

  private func verdicts(_ verdicts: MailVerdicts?) -> some View {
    Button { verdictsOpen.toggle() } label: {
      block {
        if let verdicts {
          Text(MailText.spamLine(verdicts)).font(theme.font(.caption))
            .foregroundStyle(verdicts.spam == "high" ? theme.warning : verdicts.spam == "medium" ? theme.text : theme.accent)
          if verdictsOpen {
            ForEach(MailText.verdictLines(verdicts), id: \.self) { small("· " + $0) }
          } else {
            small("tap for what the box checked")
          }
        } else {
          small("not judged (an older box)")
        }
      }
      .multilineTextAlignment(.leading)
    }
    .buttonStyle(.plain)
  }

  private func attachments(_ list: [MailAttachment]) -> some View {
    block {
      TerminalSectionLabel(text: "Attachments")
      ForEach(list) { one in
        Button {
          Task {
            guard let data = await model.attachment(one) else { return }
            savingName = MailText.fileName(one.name)
            saving = MailFile(data: data)
          }
        } label: {
          Text(MailText.attachmentLine(one))
            .font(theme.font(.caption))
            .foregroundStyle(one.kept ? theme.accent : theme.textDim)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
        }
        .disabled(!one.kept)
      }
      small("a tap saves a file where you choose; nothing is opened by the app")
    }
  }

  @ViewBuilder
  private func actions(_ row: MailRow) -> some View {
    FlowRows(spacing: 18) {
      link("[ reply ]") { model.reply(all: false) }
      if row.to.count + row.cc.count > 1 { link("[ reply to all ]") { model.reply(all: true) } }
      link("[ forward ]") { model.forward() }
      if row.incoming {
        link(row.state == "archived" ? "[ unarchive ]" : "[ archive ]") { Task { await model.toggleArchived() } }
        link("[ mark unread ]") { Task { await model.markUnread() } }
      }
      Button(model.deleteArmed ? "[ delete, sure? ]" : "[ delete ]") { Task { await model.delete() } }
        .font(theme.font(.callout))
        .foregroundStyle(theme.warning)
        .frame(minHeight: 32)
    }
    if model.deleteArmed {
      Text("A second tap deletes the message, its attachments and the sealed original.")
        .font(theme.font(.caption)).foregroundStyle(theme.warning)
    }
    if !model.note.isEmpty { small(model.note) }
  }

  // MARK: Writing

  private func field(_ path: WritableKeyPath<MailDraft, String>) -> Binding<String> {
    Binding(get: { model.draft?[keyPath: path] ?? "" }, set: { model.draft?[keyPath: path] = $0 })
  }

  @ViewBuilder
  private var composer: some View {
    if let draft = model.draft {
      link("‹ discard") { model.draft = nil }
      TerminalSectionLabel(text: draft.title)
      GhostTextField(label: "To", placeholder: "addresses, comma between", text: field(\.to), keyboardType: .emailAddress)
      GhostTextField(label: "Cc", placeholder: "", text: field(\.cc), keyboardType: .emailAddress)
      GhostTextField(label: "Subject", placeholder: "", text: field(\.subject))
      TextField("", text: field(\.body), prompt: Text("your text").foregroundStyle(theme.textDim), axis: .vertical)
        .font(theme.font(.body))
        .lineLimit(8...)
        .padding(14)
        .overlay { RoundedRectangle(cornerRadius: 12).stroke(theme.border, lineWidth: 1) }
        .accessibilityLabel("Message text")
      if draft.kind == .reply || draft.kind == .replyAll {
        Toggle("quote the message under your text", isOn: Binding(
          get: { model.draft?.quote ?? true }, set: { model.draft?.quote = $0 }
        ))
        .font(theme.font(.callout))
        .tint(theme.accentDim)
      }
      if draft.kind == .forward { small("the forwarded message and its kept attachments go under your text") }
      GhostButton(title: model.sending ? "Sending…" : "Send") { Task { await model.send() } }
        .disabled(model.sending || draft.outgoing.to.isEmpty)
        .accessibilityIdentifier("mail.send")
      if !model.sendError.isEmpty { GhostErrorBanner(message: model.sendError) }
      small("the box signs it with its own key and hands it to the relay, which delivers it; SENT shows when it landed or bounced")
    }
  }
}

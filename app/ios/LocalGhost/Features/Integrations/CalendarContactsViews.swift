import SwiftUI

/// The box's copy of the phone's calendar: the next thirty days by day, or what a search finds.
struct CalendarView: View {
  @Environment(GhostTheme.self) private var theme
  @State private var confirmingForget = false
  let model: CalendarModel

  var body: some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          TerminalSectionLabel(text: "Calendar")
          GhostTextField(label: "Search", placeholder: "a name, a place, a word", text: Bindable(model).search)
            .accessibilityIdentifier("calendar.search")

          switch model.load {
          case .loading:
            BoxAsking()
          case .failed(let why):
            GhostErrorBanner(message: why)
          case .loaded:
            if let meta = model.page?.meta {
              Text(model.updated(meta))
                .font(theme.font(.caption))
                .foregroundStyle(theme.textDim)
            }
            if model.days.isEmpty {
              Text(model.search.isEmpty
                ? "Nothing in the next thirty days. The box holds what a phone sends it; this iPhone does not send its calendar yet."
                : "Nothing matches.")
                .font(theme.font(.callout))
                .foregroundStyle(theme.textDim)
            }
            ForEach(model.days, id: \.day) { day in
              Text(day.day.formatted(.dateTime.weekday(.wide).day().month(.wide)).uppercased())
                .font(theme.font(.caption))
                .foregroundStyle(theme.accent)
                .padding(.top, 6)
              ForEach(day.events) { event in
                eventRow(event)
              }
            }
          }

          if let error = model.actionError { GhostErrorBanner(message: error) }
          if model.page?.meta != nil {
            GhostButton(title: "Forget the calendar on the box", wrapsTitle: true) { confirmingForget = true }
              .disabled(model.working)
              .padding(.top, 12)
              .accessibilityIdentifier("calendar.forget")
          }
        }
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      .refreshable { await model.refresh() }
    }
    .task(id: model.search) {
      // a search waits for the typing to stop
      if !model.search.isEmpty { try? await Task.sleep(for: .milliseconds(350)) }
      guard !Task.isCancelled else { return }
      await model.refresh()
    }
    .confirmationDialog("Forget the calendar on the box?", isPresented: $confirmingForget, titleVisibility: .visible) {
      Button("Forget it", role: .destructive) { Task { await model.forget() } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Every event the box holds goes. A phone that sends its calendar sends it again.")
    }
  }

  private func eventRow(_ event: HomeCalendarEvent) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .firstTextBaseline) {
        Text(event.title.isEmpty ? "(no title)" : event.title)
          .font(theme.font(.body, weight: .semibold))
          .foregroundStyle(theme.text)
        Spacer()
        Text(model.when(event))
          .font(theme.font(.caption))
          .foregroundStyle(theme.textDim)
      }
      if let location = event.location, !location.isEmpty {
        Text(location).font(theme.font(.callout)).foregroundStyle(theme.textDim)
      }
      if let calendar = event.calendar, !calendar.isEmpty {
        Text(calendar).font(theme.font(.caption)).foregroundStyle(theme.accentDim)
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(theme.surface)
    .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
  }
}

/// The box's copy of the phone's contacts: starred first, then by name; a search over names,
/// work, numbers and addresses.
struct ContactsView: View {
  @Environment(GhostTheme.self) private var theme
  @State private var confirmingForget = false
  let model: ContactsModel

  var body: some View {
    GhostScreen {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 12) {
          TerminalSectionLabel(text: "Contacts")
          GhostTextField(label: "Search", placeholder: "a name, a number, an address", text: Bindable(model).search)
            .accessibilityIdentifier("contacts.search")

          switch model.load {
          case .loading:
            BoxAsking()
          case .failed(let why):
            GhostErrorBanner(message: why)
          case .loaded:
            if let meta = model.page?.meta {
              Text(model.updated(meta))
                .font(theme.font(.caption))
                .foregroundStyle(theme.textDim)
            }
            if model.page?.contacts.isEmpty ?? true {
              Text(model.search.isEmpty
                ? "The box holds no contacts. It holds what a phone sends it; this iPhone does not send its contacts yet."
                : "Nobody matches.")
                .font(theme.font(.callout))
                .foregroundStyle(theme.textDim)
            }
            ForEach(model.page?.contacts ?? []) { contact in
              contactRow(contact)
            }
          }

          if let error = model.actionError { GhostErrorBanner(message: error) }
          if model.page?.meta != nil {
            GhostButton(title: "Forget the contacts on the box", wrapsTitle: true) { confirmingForget = true }
              .disabled(model.working)
              .padding(.top, 12)
              .accessibilityIdentifier("contacts.forget")
          }
        }
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      .refreshable { await model.refresh() }
    }
    .task(id: model.search) {
      if !model.search.isEmpty { try? await Task.sleep(for: .milliseconds(350)) }
      guard !Task.isCancelled else { return }
      await model.refresh()
    }
    .confirmationDialog("Forget the contacts on the box?", isPresented: $confirmingForget, titleVisibility: .visible) {
      Button("Forget them", role: .destructive) { Task { await model.forget() } }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Every contact the box holds goes. A phone that sends its contacts sends them again.")
    }
  }

  private func contactRow(_ contact: BoxContact) -> some View {
    let open = model.expanded == contact.key
    return Button {
      model.toggle(contact.key)
    } label: {
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text((contact.starred ? "★ " : "") + (contact.name.isEmpty ? "(no name)" : contact.name))
            .font(theme.font(.body, weight: .semibold))
            .foregroundStyle(theme.text)
          Spacer()
        }
        if let work = contact.work {
          Text(work).font(theme.font(.callout)).foregroundStyle(theme.textDim)
        }
        if open {
          ForEach(contact.numbers, id: \.self) { number in
            detail(number.label, number.number)
          }
          ForEach(contact.emails, id: \.self) { email in
            detail(email.label, email.address)
          }
          if let birthday = contact.birthdayText {
            detail("birthday", birthday)
          }
        }
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .background(theme.surface)
    .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
  }

  private func detail(_ label: String?, _ value: String) -> some View {
    HStack(alignment: .firstTextBaseline) {
      Text((label?.isEmpty == false ? label! : "·").lowercased())
        .font(theme.font(.caption))
        .foregroundStyle(theme.accentDim)
        .frame(width: 80, alignment: .leading)
      Text(value)
        .font(theme.font(.callout))
        .foregroundStyle(theme.text)
        .textSelection(.enabled)
    }
  }
}

/// "> asking the box..."
struct BoxAsking: View {
  @Environment(GhostTheme.self) private var theme

  var body: some View {
    Text("> asking the box...")
      .font(theme.font(.callout))
      .foregroundStyle(theme.textDim)
  }
}

import SwiftUI

/// INTEGRATIONS: what the box holds from outside it, each opening its own screen. The box's
/// other sources (Wikipedia, the maps, the feeds) are not on iOS yet.
struct IntegrationsView: View {
  @Environment(GhostTheme.self) private var theme
  let onOpen: (HomeLink) -> Void

  private let rows: [(link: HomeLink, glyph: String, title: String, what: String)] = [
    (.calendar, "▤", "Calendar", "The events a phone sent the box: the next thirty days, and a search."),
    (.contacts, "☏", "Contacts", "The people a phone sent the box, starred first."),
  ]

  var body: some View {
    GhostScreen {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          TerminalSectionLabel(text: "Integrations")
          ForEach(rows, id: \.title) { row in
            Button { onOpen(row.link) } label: {
              HStack(alignment: .top, spacing: 12) {
                Text(row.glyph)
                  .font(theme.font(.title3))
                  .foregroundStyle(theme.accent)
                VStack(alignment: .leading, spacing: 4) {
                  Text(row.title.uppercased())
                    .font(theme.font(.body, weight: .semibold))
                    .foregroundStyle(theme.text)
                  Text(row.what)
                    .font(theme.font(.callout))
                    .foregroundStyle(theme.textDim)
                    .multilineTextAlignment(.leading)
                }
                Spacer()
                Text("›").foregroundStyle(theme.accent)
              }
              .padding(14)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(theme.surface)
              .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("integrations.\(row.title.lowercased())")
          }
          Text("The box's other sources (Wikipedia, the maps, the news feeds) are not on iOS yet.")
            .font(theme.font(.caption))
            .foregroundStyle(theme.textDim)
            .padding(.top, 6)
        }
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
    }
  }
}

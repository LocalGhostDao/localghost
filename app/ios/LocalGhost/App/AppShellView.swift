import SwiftUI

enum AppDestination: String, CaseIterable, Identifiable {
  case home
  case chat
  case chats
  case gallery
  case map
  case phrases
  case health
  case mail
  case checkIn
  case memories
  case sync
  case integrations
  case boxStatus
  case shadow
  case models
  case notifications
  case connectors
  case codes
  case settings
  case permissions
  case glossary
  case about

  var id: Self { self }

  var label: String {
    switch self {
    case .home: "HOME"
    case .chat: "CHAT"
    case .chats: "CHATS"
    case .gallery: "GALLERY"
    case .map: "MAP"
    case .phrases: "PHRASES"
    case .health: "HEALTH"
    case .mail: "MAIL"
    case .checkIn: "CHECK-IN"
    case .memories: "MEMORIES"
    case .sync: "SYNC"
    case .integrations: "INTEGRATIONS"
    case .boxStatus: "BOX STATUS"
    case .shadow: "SHADOW"
    case .models: "MODELS"
    case .notifications: "NOTIFICATIONS"
    case .connectors: "CONNECTORS"
    case .codes: "CODES"
    case .settings: "SETTINGS"
    case .permissions: "PERMISSIONS"
    case .glossary: "GLOSSARY"
    case .about: "ABOUT"
    }
  }

  var glyph: String {
    switch self {
    case .home: "⌂"
    case .chat: "›_"
    case .chats: "◇"
    case .gallery: "▦"
    case .map: "◎"
    case .phrases: "»"
    case .health: "♥"
    case .mail: "✉"
    case .checkIn: "◐"
    case .memories: "◇"
    case .sync: "⇅"
    case .integrations: "⊛"
    case .boxStatus: "◉"
    case .shadow: "◑"
    case .models: "▢"
    case .notifications: "△"
    case .connectors: "⊹"
    case .codes: "⚿"
    case .settings: "⚙"
    case .permissions: "⊡"
    case .glossary: "≣"
    case .about: "?"
    }
  }

  static let primary: [Self] = [.home, .chat]
  /// Routes reached from contextual navigation rather than a permanent drawer row.
  static let secondary: [Self] = [.chats]
  static let archive: [Self] = [.gallery, .map, .phrases, .health, .mail, .checkIn, .memories, .sync]
  static let box: [Self] = [.integrations, .boxStatus, .shadow, .models, .notifications, .connectors, .codes]
  static let application: [Self] = [.settings, .permissions, .glossary, .about]
}

/// The signed-in application shell. Its information architecture mirrors Android; feature views
/// replace the placeholders one at a time without changing how people move around the app.
struct AppShellView: View {
  @Environment(GhostTheme.self) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var destination: AppDestination = .home
  @State private var drawerOpen = false
  @State private var homeDetail: HomeLink?
  /// What MAIL and SHADOW open on when a notification sent the person there.
  @State private var openMail: Int64 = 0
  @State private var openShadow = ""
  @State private var verifying = false
  @State private var chatModel: ChatModel
  @State private var homeModel: HomeModel
  @State private var homeLocation: HomeLocationSource
  @State private var permissionsModel: PermissionsModel
  @State private var notificationsModel: NotificationsModel
  @State private var calendarModel: CalendarModel
  @State private var contactsModel: ContactsModel
  @State private var cryptoModel: CryptoModel
  @State private var newsModel: NewsModel
  @State private var memoriesModel: MemoriesModel
  @State private var galleryModel: GalleryModel
  @State private var frameImages: FrameImages
  @State private var sourcesModel: SourcesModel
  @State private var feedsModel: NewsFeedsModel
  @State private var wikiModel: WikiModel
  @State private var syncModel: PhotoSyncModel
  @State private var deviceDataModel: DeviceDataModel
  @State private var backgroundModel = BackgroundModel()
  @State private var healthModel: HealthModel
  @State private var mapModel: MapModel
  @State private var mapDay = ""
  @State private var phrasesModel: PhrasesModel
  @State private var memoryTop: MemoryTopModel

  let preferences: AppPreferences

  let boxModel: BoxModel
  let onLock: () -> Void
  let onForgotten: () -> Void

  init(
    boxModel: BoxModel,
    preferences: AppPreferences = AppPreferences(),
    onLock: @escaping () -> Void,
    onForgotten: @escaping () -> Void
  ) {
    self.preferences = preferences
    self.boxModel = boxModel
    self.onLock = onLock
    self.onForgotten = onForgotten
    let location = HomeLocationSource()
    _homeLocation = State(initialValue: location)
    _permissionsModel = State(initialValue: PermissionsModel(client: .live(location: location)))
    _chatModel = State(initialValue: ChatModel(
      client: { try boxModel.authenticatedClient() }, web: WebSearch.shared,
      engine: { WebEngine(braveKey: preferences.searchBrave ? SearchKey.load() : "") },
      position: { preferences.weatherLocation ? location.latestAndRefresh() : nil }, phone: ApplePhoneModel()
    ))
    _notificationsModel = State(initialValue: NotificationsModel(client: { try boxModel.authenticatedClient() }))
    _calendarModel = State(initialValue: CalendarModel(client: { try boxModel.authenticatedClient() }))
    _contactsModel = State(initialValue: ContactsModel(client: { try boxModel.authenticatedClient() }))
    _cryptoModel = State(initialValue: CryptoModel(client: { try boxModel.authenticatedClient() }))
    _newsModel = State(initialValue: NewsModel(client: { try boxModel.authenticatedClient() }))
    _memoriesModel = State(initialValue: MemoriesModel(client: { try boxModel.authenticatedClient() }))
    _galleryModel = State(initialValue: GalleryModel(client: { try boxModel.authenticatedClient() }))
    _frameImages = State(initialValue: FrameImages(client: { try boxModel.authenticatedClient() }))
    _sourcesModel = State(initialValue: SourcesModel(client: { try boxModel.authenticatedClient() }))
    _feedsModel = State(initialValue: NewsFeedsModel(client: { try boxModel.authenticatedClient() }))
    _wikiModel = State(initialValue: WikiModel(client: { try boxModel.authenticatedClient() }))
    _syncModel = State(initialValue: PhotoSyncModel(client: { try boxModel.authenticatedClient() }))
    _healthModel = State(initialValue: HealthModel(client: { try boxModel.authenticatedClient() }))
    _phrasesModel = State(initialValue: PhrasesModel(
      client: { try boxModel.authenticatedClient() },
      position: { preferences.weatherLocation ? location.latestAndRefresh() : nil },
      changed: { GlanceKeeper.redraw() }
    ))
    let trail = TrailRecorder.shared
    _memoryTop = State(initialValue: MemoryTopModel(
      client: { try boxModel.authenticatedClient() }, lastPoint: { trail.points.max { $0.ts < $1.ts } }
    ))
    _mapModel = State(initialValue: MapModel(
      client: { try boxModel.authenticatedClient() },
      waitingPoints: { trail.points }, forgetPoints: { trail.forget($0) },
      sendTrail: { await trail.send(client: { try boxModel.authenticatedClient() }) }
    ))
    _deviceDataModel = State(initialValue: DeviceDataModel(
      client: { try boxModel.authenticatedClient() },
      device: { (try? boxModel.settingsSnapshot())?.deviceName ?? "iPhone" }
    ))
    _homeModel = State(initialValue: HomeModel(
      client: { try boxModel.authenticatedClient() },
      location: { location.latestAndRefresh() },
      cache: boxModel.homeCache,
      feedsEnabled: { preferences.fetchPublicFeeds },
      glance: { GlanceKeeper.keep($0, $1) }
    ))
  }

  var body: some View {
    GeometryReader { proxy in
      let drawerWidth = min(360, proxy.size.width * 0.82)

      ZStack(alignment: .leading) {
        VStack(spacing: 0) {
          AppTopBar(
            title: homeDetail.map(homeDetailTitle) ?? destination.label,
            openMenu: { setDrawer(open: true) },
            goHome: homeDetail == nil && destination == .home ? nil : {
              homeDetail = nil
              destination = .home
            },
            chatModel: homeDetail == nil && destination == .chat ? chatModel : nil,
            onNewChat: {
              chatModel.newConversation()
              destination = .chat
            }
          )

          destinationView
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(theme.background)
        .allowsHitTesting(!drawerOpen)

        if drawerOpen {
          theme.background.opacity(0.72)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { setDrawer(open: false) }
            .accessibilityLabel("Close menu")
            .accessibilityAddTraits(.isButton)
        }

        AppDrawer(
          selection: destination,
          connected: boxModel.status != nil,
          conversations: chatModel.recentConversations,
          activeChatID: chatModel.activeChatID,
          onSelect: select,
          onSelectConversation: openConversation,
          onNewConversation: {
            chatModel.newConversation()
            setDrawer(open: false)
          },
          onDeleteConversation: { id in
            Task { await chatModel.deleteConversation(id) }
          },
          onSeeAllChats: {
            homeDetail = nil
            destination = .chats
            setDrawer(open: false)
          },
          onLock: {
            setDrawer(open: false)
            chatModel.resetForLock()
            onLock()
          }
        )
        .frame(width: drawerWidth)
        .offset(x: drawerOpen ? 0 : -drawerWidth)
        .allowsHitTesting(drawerOpen)
        .accessibilityHidden(!drawerOpen)
        .gesture(
          DragGesture(minimumDistance: 12)
            .onEnded { value in
              if value.translation.width < -48 {
                setDrawer(open: false)
              }
            }
        )

        if !drawerOpen {
          Color.clear
            .contentShape(Rectangle())
            .frame(width: 22)
            .frame(maxHeight: .infinity)
            .gesture(
              DragGesture(minimumDistance: 12)
                .onEnded { value in
                  if value.translation.width > 48 {
                    setDrawer(open: true)
                  }
                }
            )
            .accessibilityHidden(true)
        }
      }
      .clipped()
    }
    .background(theme.background.ignoresSafeArea())
    .task {
      homeLocation.setEnabled(preferences.weatherLocation)
      homeLocation.start()
      await chatModel.start()
    }
    .onChange(of: NotificationTaps.shared.waiting, initial: true) {
      if let link = NotificationTaps.shared.take() { follow(link) }
    }
    .onDisappear {
      // locked or forgotten: a run in flight goes no further
      syncModel.stop()
    }
    .onChange(of: preferences.weatherLocation) { _, enabled in
      homeLocation.setEnabled(enabled)
    }
    .onChange(of: preferences.fetchPublicFeeds) { _, enabled in
      if !enabled { homeModel.cancelFeedRefresh() }
    }
    .onChange(of: homeLocation.latest) { old, new in
      guard old == nil, new != nil else { return }
      Task { await homeModel.refresh() }
    }
  }

  @ViewBuilder
  private var destinationView: some View {
    if let homeDetail {
      switch homeDetail {
      case .calendar:
        CalendarView(model: calendarModel)
      case .contacts:
        ContactsView(model: contactsModel)
      case .crypto:
        CryptoView(model: cryptoModel, onOpenCoin: { self.homeDetail = .coin($0) })
      case .coin(let symbol):
        CoinScreen(symbol: symbol, client: { try boxModel.authenticatedClient() })
          .id(symbol)
      case .news:
        NewsView(model: newsModel)
      case .story(let id):
        NewsView(model: newsModel, focus: id)
          .id(id)
      case .weather:
        WeatherDetailView(weather: homeModel.weather)
      case .day(let date):
        DayScreen(date: date, images: frameImages, client: { try boxModel.authenticatedClient() })
          .id(date)
      case .source(let id):
        SourceDetailView(model: sourcesModel, id: id, onOpen: openHomeLink)
          .id(id)
      case .feeds:
        NewsFeedsView(model: feedsModel)
      case .wikipedia:
        WikipediaView(model: wikiModel)
      default:
        PendingFeatureView(label: homeDetailTitle(homeDetail))
      }
    } else {
      switch destination {
      case .home:
        HomeView(
          model: homeModel,
          continuing: continuingPrompt,
          onAsk: askFromHome,
          onNewChat: { chatModel.newConversation() },
          onOpenChat: { destination = .chat },
          onOpen: openHomeLink
        )
      case .chat:
        ChatView(model: chatModel, client: client, onModels: { select(.models) })
      case .chats:
        ChatHistoryView(
          model: chatModel,
          onAudit: { follow(.shadow("chat:\($0)")) },
          onOpenConversation: { destination = .chat },
          onNewConversation: { destination = .chat }
        )
      case .boxStatus:
        BoxStatusView(model: boxModel, client: client) {
          chatModel.resetForLock()
          onForgotten()
        }
      case .settings where verifying:
        VerifyView(onBack: { verifying = false })
      case .settings:
        SettingsView(
          box: boxModel, chat: chatModel, preferences: preferences, client: client,
          onPermissions: { select(.permissions) },
          onVerify: { verifying = true },
          onLock: { chatModel.resetForLock(); onLock() },
          onForgotten: { chatModel.resetForLock(); onForgotten() }
        )
      case .permissions:
        PermissionsView(model: permissionsModel)
      case .memories:
        MemoriesView(model: memoriesModel, top: memoryTop, images: frameImages, onOpenDay: { homeDetail = .day($0) })
      case .sync:
        SyncView(
          model: syncModel, data: deviceDataModel, background: backgroundModel, health: healthModel,
          trail: TrailRecorder.shared, client: { try boxModel.authenticatedClient() },
          onPermissions: { select(.permissions) }
        )
      case .checkIn:
        CheckInView(client: client, onOpenDay: { homeDetail = .day($0) })
      case .health:
        HealthStatsView(client: client, onOpenDay: { homeDetail = .day($0) }, onSync: { select(.sync) })
      case .map:
        GhostMapView(
          model: mapModel, day: mapDay, images: frameImages, client: client, onOpenDay: { homeDetail = .day($0) }
        )
      case .phrases:
        PhrasesView(model: phrasesModel)
      case .models:
        ModelsView(chat: chatModel, phone: ApplePhoneModel(), client: client)
      case .mail:
        MailView(open: openMail, client: client).id(openMail)
      case .shadow:
        ShadowView(open: openShadow, client: client, onOpenChat: openConversation).id(openShadow)
      case .codes:
        CodesView(client: client)
      case .connectors:
        ConnectorsView(onIntegrations: { select(.integrations) })
      case .gallery:
        GalleryView(model: galleryModel, images: frameImages)
      case .integrations:
        IntegrationsView(model: sourcesModel, onOpen: openHomeLink)
      case .notifications:
        NotificationsView(model: notificationsModel, background: backgroundModel, onOpen: follow)
      case .glossary:
        GlossaryView()
      case .about:
        AboutView()
      }
    }
  }

  /// The signed-in channel, for the screens that make their own model.
  private var client: @MainActor () throws -> any BoxRequesting {
    { try boxModel.authenticatedClient() }
  }

  private var continuingPrompt: String {
    guard let touched = chatModel.lastTouchedAt,
          Date().timeIntervalSince(touched) <= 20 * 60
    else { return "" }
    return chatModel.lastUserPrompt ?? ""
  }

  private func askFromHome(_ question: String) -> Bool {
    if chatModel.messages.isEmpty
      || chatModel.lastTouchedAt.map({ Date().timeIntervalSince($0) > 20 * 60 }) != false
    {
      chatModel.newConversation()
    }
    guard chatModel.send(question) else { return false }
    destination = .chat
    return true
  }

  private func openConversation(_ id: Int64) {
    homeDetail = nil
    destination = .chat
    setDrawer(open: false)
    Task { await chatModel.openConversation(id) }
  }

  private func openHomeLink(_ link: HomeLink) {
    switch link {
    case .memory(let id):
      select(.memories)
      Task { await memoriesModel.focus(id) }
    case .memories:
      memoriesModel.close()
      select(.memories)
    default:
      homeDetail = link
    }
  }

  private func homeDetailTitle(_ link: HomeLink) -> String {
    switch link {
    case .crypto, .coin: "CRYPTO"
    case .weather: "WEATHER"
    case .calendar: "CALENDAR"
    case .contacts: "CONTACTS"
    case .news, .story: "NEWS"
    case .memories, .memory: "MEMORIES"
    case .day(let date): date
    case .wikipedia: "WIKIPEDIA"
    case .feeds: "NEWS FEEDS"
    case .source: "INTEGRATIONS"
    }
  }

  /// Where a notification leads, tapped in the list or outside the app.
  private func follow(_ link: NotificationLink) {
    switch link {
    case .nowhere, .notifications: select(.notifications)
    case .status: select(.boxStatus)
    case .checkIn: select(.checkIn)
    case .map(let day):
      select(.map)
      mapDay = day
    case .memories: openHomeLink(.memories)
    case .phrases: select(.phrases)
    case .story(let id):
      select(.home)
      homeDetail = .story(id)
    case .near:
      openHomeLink(.memories)
      Task { await memoryTop.show(.near) }
    case .memory(let id): openHomeLink(.memory(id))
    case .mail(let id):
      select(.mail)
      openMail = id
    case .shadow(let argument):
      select(.shadow)
      openShadow = argument
    case .news, .calendar, .day:
      select(.home)
      homeDetail = link == .news ? .news : link == .calendar ? .calendar : homeDetail
      if case .day(let date) = link { homeDetail = .day(date) }
    }
  }

  private func select(_ newDestination: AppDestination) {
    homeDetail = nil
    mapDay = ""
    openMail = 0
    openShadow = ""
    verifying = false
    destination = newDestination
    setDrawer(open: false)
  }

  private func setDrawer(open: Bool) {
    withAnimation((reduceMotion || preferences.reduceMotion) ? nil : .easeOut(duration: 0.2)) {
      drawerOpen = open
    }
  }
}

private struct AppTopBar: View {
  @Environment(GhostTheme.self) private var theme

  let title: String
  let openMenu: () -> Void
  let goHome: (() -> Void)?
  let chatModel: ChatModel?
  let onNewChat: () -> Void

  var body: some View {
    HStack(spacing: 14) {
      Button(action: openMenu) {
        Text("☰")
          .font(theme.font(.title2))
          .foregroundStyle(theme.accent)
          .frame(width: 44, height: 44)
          .contentShape(Rectangle())
      }
      .accessibilityLabel("Open menu")
      .accessibilityIdentifier("shell.menu")

      if let goHome {
        Button(action: goHome) { titleContent(showBack: true) }
          .buttonStyle(.plain)
          .accessibilityLabel("Back to Home")
      } else {
        titleContent(showBack: false)
      }

      Spacer()

      if let chatModel {
        Button { chatModel.toggleIncognito() } label: {
          VStack(spacing: 0) {
            Text(chatModel.incognito ? "◉" : "◎")
              .font(theme.font(.headline))
            Text(chatModel.incognito ? "incognito" : "saved")
              .font(theme.font(.caption2))
          }
          .foregroundStyle(chatModel.incognito ? theme.warning : theme.textDim)
        }
        .disabled(chatModel.isGenerating)
        .accessibilityLabel(chatModel.incognito ? "Incognito on: not saved" : "Incognito off: saved on the box")
        .accessibilityIdentifier("chat.incognito")

        Button { chatModel.setWebMode(chatModel.webMode.next) } label: {
          VStack(spacing: 0) {
            Text(chatModel.webMode == .off ? "○" : chatModel.webMode == .auto ? "◍" : "●")
              .font(theme.font(.headline))
            Text(chatModel.webMode == .off ? "no web" : chatModel.webMode == .auto ? "web auto" : "web on")
              .font(theme.font(.caption2))
          }
          .foregroundStyle(chatModel.webMode == .on ? theme.accent : theme.textDim)
        }
        .accessibilityLabel("Web search: \(chatModel.webMode.rawValue)")
        .accessibilityIdentifier("chat.web")

        Button { chatModel.cycleAnswerLength() } label: {
          VStack(spacing: 0) {
            Text(chatModel.answerLength.glyph)
              .font(theme.font(.headline))
            Text(chatModel.answerLength.rawValue)
              .font(theme.font(.caption2))
          }
          .foregroundStyle(chatModel.answerLength == .long ? theme.accent : theme.textDim)
        }
        .accessibilityLabel("Answer length: \(chatModel.answerLength.rawValue)")
        .accessibilityIdentifier("chat.answer-length")

        Button(action: onNewChat) {
          Text("＋")
            .font(theme.font(.title2))
            .foregroundStyle(theme.accent)
            .frame(width: 36, height: 44)
        }
        .accessibilityLabel("New chat")
        .accessibilityIdentifier("chat.new")
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .background(theme.background)
    .overlay(alignment: .bottom) {
      Rectangle()
        .fill(theme.border)
        .frame(height: 1)
    }
  }

  private func titleContent(showBack: Bool) -> some View {
    HStack(spacing: 8) {
      if showBack {
        Text("‹").foregroundStyle(theme.accent)
      }
      GhostMark(width: 22)
      Text(title)
        .font(theme.font(.headline))
        .foregroundStyle(theme.text)
        .lineLimit(1)
    }
  }
}

private struct AppDrawer: View {
  @Environment(GhostTheme.self) private var theme

  let selection: AppDestination
  let connected: Bool
  let conversations: [ChatSummary]
  let activeChatID: Int64?
  let onSelect: (AppDestination) -> Void
  let onSelectConversation: (Int64) -> Void
  let onNewConversation: () -> Void
  let onDeleteConversation: (Int64) -> Void
  let onSeeAllChats: () -> Void
  let onLock: () -> Void
  @State private var showMoreChats = false
  @State private var armedDeleteID: Int64?

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 12) {
          GhostMark(width: 32)
          Text("LOCALGHOST")
            .font(theme.font(.title2))
            .foregroundStyle(theme.accent)
        }

        HStack(spacing: 8) {
          Text(connected ? "●" : "○")
            .foregroundStyle(connected ? theme.accent : theme.textDim)
          Text(connected ? "connected to the box" : "not connected")
            .foregroundStyle(theme.textDim)
        }
        .font(theme.font(.caption))
        .padding(.top, 8)
        .padding(.bottom, 28)

        ForEach(AppDestination.primary) { row($0) }

        if !conversations.isEmpty {
          recentChats
        }

        drawerSection("YOUR ARCHIVE", destinations: AppDestination.archive)
        drawerSection("THE BOX", destinations: AppDestination.box)

        Rectangle()
          .fill(theme.border)
          .frame(height: 1)
          .padding(.vertical, 16)

        ForEach(AppDestination.application) { row($0) }
        DrawerRow(glyph: "⏻", label: "LOCK", selected: false, action: onLock)
          .accessibilityIdentifier("shell.lock")
      }
      .padding(20)
    }
    .scrollIndicators(.hidden)
    .background(theme.background.ignoresSafeArea())
    .overlay(alignment: .trailing) {
      Rectangle()
        .fill(theme.border)
        .frame(width: 1)
    }
  }

  private var recentChats: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("RECENT CHATS")
          .foregroundStyle(theme.accentDim)
        Spacer()
        Button("＋ new", action: onNewConversation)
          .foregroundStyle(theme.accent)
      }
      .font(theme.font(.caption))
      .padding(.top, 20)
      .padding(.bottom, 6)

      ForEach(conversations.prefix(showMoreChats ? 10 : 5)) { conversation in
        HStack(spacing: 8) {
          Button { onSelectConversation(conversation.id) } label: {
            VStack(alignment: .leading, spacing: 2) {
              Text(conversation.title.isEmpty ? "(untitled)" : conversation.title)
                .foregroundStyle(conversation.id == activeChatID ? theme.accent : theme.text)
                .lineLimit(1)
              Text("\(chatAge(conversation.updatedAt)) · \(conversation.messages) msgs")
                .font(theme.font(.caption2))
                .foregroundStyle(theme.textDim)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)

          Button(armedDeleteID == conversation.id ? "[ delete? ]" : "✕") {
            if armedDeleteID == conversation.id {
              armedDeleteID = nil
              onDeleteConversation(conversation.id)
            } else {
              armedDeleteID = conversation.id
            }
          }
          .font(theme.font(.caption2))
          .foregroundStyle(armedDeleteID == conversation.id ? theme.warning : theme.textDim)
          .buttonStyle(.plain)
        }
        .frame(minHeight: 48)
      }

      if !showMoreChats, conversations.count > 5 {
        Button("view more ▾") { showMoreChats = true }
          .foregroundStyle(theme.accentDim)
          .font(theme.font(.caption))
          .padding(.vertical, 4)
      } else if showMoreChats || conversations.count > 10 {
        Button("see all chats ›", action: onSeeAllChats)
          .foregroundStyle(theme.accentDim)
          .font(theme.font(.caption))
          .padding(.vertical, 4)
      }
    }
  }

  private func chatAge(_ milliseconds: Int64) -> String {
    let seconds = max(0, Int64(Date().timeIntervalSince1970) - milliseconds / 1_000)
    return switch seconds {
    case ..<90: "just now"
    case ..<3_600: "\(seconds / 60)m ago"
    case ..<86_400: "\(seconds / 3_600)h ago"
    default: "\(seconds / 86_400)d ago"
    }
  }

  @ViewBuilder
  private func drawerSection(_ title: String, destinations: [AppDestination]) -> some View {
    Text(title)
      .font(theme.font(.caption))
      .foregroundStyle(theme.accentDim)
      .padding(.top, 20)
      .padding(.bottom, 6)
      .accessibilityAddTraits(.isHeader)

    ForEach(destinations) { row($0) }
  }

  private func row(_ destination: AppDestination) -> some View {
    DrawerRow(
      glyph: destination.glyph,
      label: destination.label,
      selected: destination == selection
    ) {
      onSelect(destination)
    }
    .accessibilityIdentifier("shell.destination.\(destination.rawValue)")
  }
}

private struct DrawerRow: View {
  @Environment(GhostTheme.self) private var theme

  let glyph: String
  let label: String
  let selected: Bool
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 16) {
        Text(glyph)
          .font(theme.font(.title3))
          .frame(width: 36, alignment: .leading)
        Text(label)
          .font(theme.font(.body))
        Spacer()
      }
      .foregroundStyle(selected ? theme.accent : theme.text)
      .frame(minHeight: 52)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

private struct PendingFeatureView: View {
  @Environment(GhostTheme.self) private var theme

  let label: String

  var body: some View {
    GhostScreen {
      VStack(alignment: .leading, spacing: 14) {
        TerminalSectionLabel(text: label)
        Text("This part of LocalGhost is not on iOS yet.")
          .font(theme.font(.body))
          .foregroundStyle(theme.textDim)
        Spacer()
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(20)
    }
  }
}

#Preview {
  AppShellView(
    boxModel: BoxModel(
      credentialStore: PreviewShellCredentialStore(),
      keyring: KeychainDeviceKeyring(),
      sessions: KeychainSessionStore(service: "ai.localghost.app.preview.session")
    ),
    onLock: {},
    onForgotten: {}
  )
  .environment(GhostTheme())
  .preferredColorScheme(.dark)
}

private struct PreviewShellCredentialStore: CredentialStoring {
  func load() throws -> EnrolmentCredentials? { nil }
  func save(_: EnrolmentCredentials) throws {}
  func clear() throws {}
}


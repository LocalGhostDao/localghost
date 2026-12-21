import AppIntents

// The widget's buttons. NEXT and GOT IT run in the extension; SAY runs in the app, which iOS starts
// behind the lock screen for it (AudioPlaybackIntent), because a widget cannot make a sound. None of
// them needs the box or opens the app.

nonisolated struct NextCardIntent: AppIntent {
  static let title: LocalizedStringResource = "Next card"
  static let isDiscoverable = false

  @Parameter(title: "News") var news: Bool

  init() {}
  init(news: Bool) { self.news = news }

  func perform() async throws -> some IntentResult {
    GlanceTaps.next(news: news, packs: PhrasePack.bundled(), GlanceStore.defaults)
    return .result()
  }
}

nonisolated struct GotItIntent: AppIntent {
  static let title: LocalizedStringResource = "I know this phrase"
  static let isDiscoverable = false

  @Parameter(title: "Phrase") var phrase: String
  @Parameter(title: "Language") var language: String

  init() {}
  init(phrase: String, language: String) {
    self.phrase = phrase
    self.language = language
  }

  func perform() async throws -> some IntentResult {
    GlanceTaps.gotIt(phrase, lang: language, packs: PhrasePack.bundled(), GlanceStore.defaults)
    return .result()
  }
}

nonisolated struct SayPhraseIntent: AudioPlaybackIntent {
  static let title: LocalizedStringResource = "Say the phrase"
  static let isDiscoverable = false

  @Parameter(title: "Words") var words: String
  @Parameter(title: "Voice") var voice: String

  init() {}
  init(words: String, voice: String) {
    self.words = words
    self.voice = voice
  }

  func perform() async throws -> some IntentResult {
    #if !GHOST_WIDGET
      await PhraseSpeaker.shared.sayToTheEnd(words, voice: voice)
    #endif
    return .result()
  }
}

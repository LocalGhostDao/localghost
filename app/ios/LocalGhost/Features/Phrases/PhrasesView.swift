import AVFoundation
import SwiftUI
import UIKit

/// Says a phrase with the voices on this iPhone; nothing is sent anywhere.
@MainActor
final class PhraseSpeaker {
  static let shared = PhraseSpeaker()
  private let synthesiser = AVSpeechSynthesizer()

  func say(_ text: String, voice: String, slow: Bool = false) {
    guard !VoiceRecorder.shared.recording else { return }
    synthesiser.stopSpeaking(at: .immediate)
    try? AVAudioSession.sharedInstance().setCategory(.playback, options: .duckOthers)
    let words = AVSpeechUtterance(string: text)
    words.voice = AVSpeechSynthesisVoice(language: voice)
    words.rate = AVSpeechUtteranceDefaultSpeechRate * (slow ? 0.65 : 0.92)
    synthesiser.speak(words)
  }

  /// For the widget's button: iOS lets the app run only until this returns.
  func sayToTheEnd(_ text: String, voice: String) async {
    say(text, voice: voice)
    for _ in 0..<150 where synthesiser.isSpeaking { try? await Task.sleep(for: .milliseconds(100)) }
    if !VoiceRecorder.shared.recording { try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
  }

  func has(_ voice: String) -> Bool { AVSpeechSynthesisVoice(language: voice) != nil }
}

struct PhrasesView: View {
  @Environment(GhostTheme.self) private var theme
  @Environment(\.openURL) private var openURL
  @Environment(\.scenePhase) private var scenePhase
  @State private var open: Set<String> = []
  @State private var chapter = PhraseSituation.greetings
  @State private var picking: Picking?
  @State private var showing: Phrase?
  @State private var turned = false
  let model: PhrasesModel

  private enum Picking: String, Identifiable {
    case place, preview
    var id: Self { self }
  }

  var body: some View {
    GhostScreen {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 14) {
          place
          card
          if let pack = model.pack {
            day
            ForEach(model.walk) { row($0) }
            phrasebook(pack)
            emergency(pack)
            learning(pack)
            speaking(pack)
          }
          GhostButton(title: model.preview.isEmpty ? "Learn before you fly" : "Back here", wrapsTitle: true) {
            if model.preview.isEmpty { picking = .preview } else { model.look(at: "") }
          }
          small("\(model.packs.count) languages, \(model.packs.reduce(0) { $0 + $1.phrases.count }) phrases, written by a machine and "
            + "reviewed by nobody yet: if one makes a waiter laugh, say which. They live in the app, and the voice is this iPhone's own. "
            + "The country comes from your box, from the coarse position the weather uses, or from you.")
          small("On the Lock Screen and the Home Screen: hold the screen, Customise or Edit, add the LocalGhost widget. Away it shows the "
            + "phrase of the hour, at home the news and the prices.")
        }
        .foregroundStyle(theme.text)
        .padding(20)
        .frame(maxWidth: 700, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
    }
    .task {
      model.settle()
      await model.locate()
    }
    .onChange(of: scenePhase) { _, now in
      if now == .active { model.settle() }
    }
    .sheet(item: $picking) { what in
      CountryPicker(model: model, preview: what == .preview) { picking = nil }.hiddenFromSwitcher().environment(theme).preferredColorScheme(.dark)
    }
    .fullScreenCover(item: $showing) { phrase in
      ShowPhrase(phrase: phrase, form: model.form, onSay: { say(phrase, slow: true) }, onDone: { showing = nil }).hiddenFromSwitcher().environment(theme)
    }
  }

  private func small(_ words: String, _ colour: Color? = nil) -> some View {
    Text(words).font(theme.font(.caption)).foregroundStyle(colour ?? theme.textDim)
  }

  private func act(_ words: String, action: @escaping () -> Void) -> some View {
    Button("[ \(words) ]", action: action).font(theme.font(.callout)).foregroundStyle(theme.accent).frame(minHeight: 40)
  }

  private func chips<T: Hashable>(_ items: [T], selected: T?, label: @escaping (T) -> String, pick: @escaping (T) -> Void) -> some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(items, id: \.self) { item in
          let on = item == selected
          Button(label(item)) { pick(item) }
            .font(theme.font(.caption))
            .foregroundStyle(on ? theme.background : theme.accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(on ? theme.accent : theme.background)
            .overlay { Rectangle().stroke(theme.accent, lineWidth: 1) }
            .accessibilityAddTraits(on ? .isSelected : [])
        }
      }
    }
  }

  private func say(_ phrase: Phrase, slow: Bool = false) {
    guard let pack = model.pack else { return }
    PhraseSpeaker.shared.say(phrase.local(model.form), voice: pack.voice, slow: slow)
  }

  // MARK: Where

  @ViewBuilder
  private var place: some View {
    HStack(alignment: .firstTextBaseline) {
      VStack(alignment: .leading, spacing: 3) {
        TerminalSectionLabel(text: "Phrases")
        let name = CountryPicker.name(model.country)
        switch model.source {
        case .preview: Text("\(name) · a look ahead").font(theme.font(.callout))
        case .chosen: Text("\(name) · chosen by you").font(theme.font(.callout))
        case .box: Text("\(name) · from your box").font(theme.font(.callout))
        case .practice:
          Text(model.country.isEmpty ? "practice · no country yet" : "practice · no phrases for \(name)").font(theme.font(.callout))
        }
        if let pack = model.pack { small("\(pack.name) · \(pack.nativeName)" + (model.late ? " · late hours" : "")) }
      }
      Spacer()
      act("change") { picking = .place }
    }
    if model.languages.count > 1 {
      chips(model.languages.map(\.lang), selected: model.pack?.lang, label: { lang in
        model.packs.first { $0.lang == lang }?.nativeName ?? lang
      }) { lang in
        if let pack = model.packs.first(where: { $0.lang == lang }) { model.choose(language: pack) }
      }
    }
  }

  // MARK: The card

  @ViewBuilder
  private var card: some View {
    if let phrase = model.current, let pack = model.pack {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          small("\(model.slot.glyph) \(model.slot.rawValue)", theme.accentDim)
          Spacer()
          small("\(model.index + 1)/\(model.walk.count)", theme.accentDim)
        }
        Text(phrase.local(model.form)).font(theme.font(.title)).textSelection(.enabled)
        if !phrase.roman.isEmpty { Text(phrase.roman).font(theme.font(.callout)).foregroundStyle(theme.textDim) }
        Text(phrase.sayIt(model.form)).font(theme.font(.headline)).foregroundStyle(theme.accent)
        Text(phrase.en).font(theme.font(.callout)).foregroundStyle(theme.textDim)
        if !phrase.note.isEmpty { small("· \(phrase.note)") }
        FlowRows(spacing: 14) {
          act("say") { say(phrase) }
          act("slow") { say(phrase, slow: true) }
          act("next") { model.next() }
          act("show") { showing = phrase }
          if open.contains("learning") {
            let known = model.known.contains(phrase.id)
            act(known ? "✓ known" : "got it") { model.mark([phrase.id], known: !known) }
          }
        }
        if !PhraseSpeaker.shared.has(pack.voice) {
          small("No \(pack.name) voice on this iPhone: Settings › Accessibility › Spoken Content › Voices.", theme.warning)
        }
        if !pack.scriptNote.isEmpty { small(pack.scriptNote) }
      }
      .padding(18)
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay { Rectangle().stroke(theme.accent, lineWidth: 1) }
    } else {
      small("The phrases did not load.", theme.warning)
    }
  }

  private var day: some View {
    VStack(alignment: .leading, spacing: 6) {
      TerminalSectionLabel(text: "The day")
      chips(PhraseSlot.allCases, selected: model.slot, label: { "\($0.glyph) \($0.rawValue)" }) { model.show($0) }
      small(model.viewing == nil ? "now · the greeting first, then what you are most likely to need" : "looking at another part of the day")
    }
  }

  private func row(_ phrase: Phrase) -> some View {
    HStack(alignment: .center, spacing: 8) {
      Button { model.go(to: phrase) } label: {
        VStack(alignment: .leading, spacing: 2) {
          Text(phrase.local(model.form)).font(theme.font(.callout)).foregroundStyle(phrase.id == model.current?.id ? theme.accent : theme.text)
          small("\(phrase.sayIt(model.form))  ·  \(phrase.en)")
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      Button("[ say ]") { say(phrase) }.font(theme.font(.caption)).foregroundStyle(theme.accent).frame(minHeight: 40)
      if open.contains("learning"), phrase.learnable {
        let known = model.known.contains(phrase.id)
        Button(known ? "✓" : "○") { model.mark([phrase.id], known: !known) }
          .foregroundStyle(known ? theme.accent : theme.accentDim)
          .frame(width: 36, height: 40)
          .accessibilityLabel(known ? "Known" : "Not known yet")
      }
    }
  }

  // MARK: The folds

  private func fold(_ key: String, _ title: String, _ line: String, @ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Button {
        if open.contains(key) { open.remove(key) } else { open.insert(key) }
      } label: {
        VStack(alignment: .leading, spacing: 3) {
          HStack { TerminalSectionLabel(text: title); Spacer(); small(open.contains(key) ? "▴" : "▾") }
          small(line)
        }
        .multilineTextAlignment(.leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      if open.contains(key) { content() }
    }
  }

  private func phrasebook(_ pack: PhrasePack) -> some View {
    fold("book", "Phrasebook", "\(pack.phrases.count) phrases by situation") {
      let chapters = PhraseSituation.allCases.filter { s in s != .emergency && pack.phrases.contains { $0.situation == s } }
      chips(chapters, selected: chapter, label: \.label) { chapter = $0 }
      ForEach(pack.phrases.filter { $0.situation == chapter }) { row($0) }
    }
  }

  private func emergency(_ pack: PhrasePack) -> some View {
    fold("emergency", "Emergency", pack.emergency.isEmpty ? "112 works across the EU"
      : pack.emergency.map { "\($0.label) \($0.number)" }.joined(separator: "  ·  ")) {
      ForEach(pack.emergency, id: \.self) { number in
        HStack {
          Text("\(number.label)  \(number.number)").font(theme.font(.callout))
          Spacer()
          // iOS asks before it calls
          act("call") {
            let digits = number.number.filter(\.isNumber)
            if let url = URL(string: "tel:\(digits)"), !digits.isEmpty { openURL(url) }
          }
        }
      }
      ForEach(pack.phrases.filter { $0.situation == .emergency }) { row($0) }
    }
  }

  private func learning(_ pack: PhrasePack) -> some View {
    fold("learning", "Learning", "\(model.known.count) of \(pack.learnable.count) known · level \(model.band), \(PhraseEngine.levels[model.band])") {
      small("A level opens once six in ten of the one below are known. A known phrase leaves the walk and comes back now and then.")
      ForEach(1..<5) { level in
        let all = pack.learnable.filter { $0.level == level }
        if !all.isEmpty {
          let known = all.count { model.known.contains($0.id) }
          HStack {
            VStack(alignment: .leading, spacing: 2) {
              Text("\(level) · \(PhraseEngine.levels[level])").font(theme.font(.callout))
              small("\(known) of \(all.count) known")
            }
            Spacer()
            act(known < all.count ? "i know these" : "start over") { model.mark(all.map(\.id), known: known < all.count) }
          }
        }
      }
      TerminalSectionLabel(text: "Drill")
      if let card = model.drillCard() {
        Button { turned.toggle() } label: {
          VStack(alignment: .leading, spacing: 8) {
            Text(card.en).font(theme.font(.headline))
            if turned {
              Text(card.local(model.form)).font(theme.font(.headline)).foregroundStyle(theme.accent)
              small(card.sayIt(model.form))
            } else {
              small("tap to turn", theme.accentDim)
            }
          }
          .padding(16)
          .frame(maxWidth: .infinity, alignment: .leading)
          .overlay { Rectangle().stroke(theme.border, lineWidth: 1) }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        HStack(spacing: 14) {
          act("say") { say(card) }
          if turned {
            act("got it") { model.drilled(card, got: true); turned = false }
            act("again") { model.drilled(card, got: false); turned = false }
          }
        }
        small("Three in a row makes a phrase known.")
      } else {
        small("Everything solid. Order the bill in style.", theme.accent)
      }
    }
  }

  @ViewBuilder
  private func speaking(_ pack: PhrasePack) -> some View {
    if pack.genderedSpeech || model.form != .neutral {
      VStack(alignment: .leading, spacing: 6) {
        TerminalSectionLabel(text: "How you speak")
        small("Some phrases change with the speaker (obrigado / obrigada).")
        chips(SpeakerForm.allCases, selected: model.form, label: \.label) { model.choose(form: $0) }
      }
    }
  }
}

private struct CountryPicker: View {
  @Environment(GhostTheme.self) private var theme
  let model: PhrasesModel
  let preview: Bool
  let onDone: () -> Void

  static func name(_ code: String) -> String {
    code.isEmpty ? "nowhere yet" : Locale(identifier: "en_GB").localizedString(forRegionCode: code) ?? code
  }

  var body: some View {
    GhostScreen {
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 4) {
          TerminalSectionLabel(text: preview ? "Learn before you fly" : "Where are we")
          if !preview {
            row("follow my box", "the country the iPhone is in") { model.choose(country: "") }
          }
          let codes = Set(model.packs.flatMap(\.countries)).sorted { Self.name($0) < Self.name($1) }
          ForEach(codes, id: \.self) { code in
            row(Self.name(code), PhraseEngine.languages(code, model.packs).map(\.nativeName).joined(separator: " / ")) {
              if preview { model.look(at: code) } else { model.choose(country: code) }
            }
          }
          GhostButton(title: "Close", action: onDone).padding(.top, 10)
        }
        .foregroundStyle(theme.text)
        .padding(20)
      }
    }
  }

  private func row(_ name: String, _ note: String, action: @escaping () -> Void) -> some View {
    Button {
      action()
      onDone()
    } label: {
      HStack {
        Text(name).font(theme.font(.callout))
        Spacer()
        Text(note).font(theme.font(.caption)).foregroundStyle(theme.textDim)
      }
      .frame(minHeight: 40)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }
}

/// The phrase alone, bright and large: turn the iPhone to the person you are talking to.
private struct ShowPhrase: View {
  @Environment(GhostTheme.self) private var theme
  @State private var brightness: CGFloat?
  let phrase: Phrase
  let form: SpeakerForm
  let onSay: () -> Void
  let onDone: () -> Void

  private var screen: UIScreen? { UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first }

  var body: some View {
    VStack(spacing: 20) {
      Spacer()
      Text(phrase.local(form)).font(.system(size: 44, weight: .semibold)).foregroundStyle(.white).minimumScaleFactor(0.4)
      if !phrase.roman.isEmpty { Text(phrase.roman).font(theme.font(.title3)).foregroundStyle(theme.textDim) }
      Text(phrase.en).font(theme.font(.body)).foregroundStyle(theme.textDim)
      Spacer()
      HStack(spacing: 24) {
        Button("[ say it slowly ]", action: onSay)
        Button("[ close ]", action: onDone)
      }
      .font(theme.font(.callout))
      .foregroundStyle(theme.accent)
    }
    .multilineTextAlignment(.center)
    .padding(28)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.black.ignoresSafeArea())
    .contentShape(Rectangle())
    .onTapGesture(perform: onDone)
    .onAppear {
      brightness = screen?.brightness
      screen?.brightness = 1
    }
    .onDisappear { if let brightness { screen?.brightness = brightness } }
  }
}

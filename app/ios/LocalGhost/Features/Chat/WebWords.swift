import Foundation

private nonisolated func matches(_ text: String, _ pattern: String) -> Bool {
  text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
}

private nonisolated func found(_ text: String, _ pattern: String, sensitive: Bool = false) -> [String] {
  var out: [String] = []
  var from = text.startIndex
  while from < text.endIndex, let range = text.range(
    of: pattern, options: sensitive ? .regularExpression : [.regularExpression, .caseInsensitive], range: from..<text.endIndex
  ) {
    out.append(String(text[range]))
    from = range.isEmpty ? text.index(after: range.upperBound) : range.upperBound
  }
  return out
}

/// Whether the chat looks things up: never, when the question needs the outside world, or always.
nonisolated enum ChatWebMode: String, CaseIterable, Sendable {
  case off, auto, on
  var next: Self { self == .off ? .auto : self == .auto ? .on : .off }
}

/// The last look at a search before it leaves the iPhone. The box writes the searches and holds
/// them to this rule first; it is applied again here, where the request is made. One is withheld
/// when it speaks in the first person, holds an e-mail address, or seven digits in a run.
nonisolated enum QueryGuard {
  private static let firstPerson = #"\b(my|mine|myself|our|ours|i'm|i’m|i've|i’ve|i'd|i'll)\b|\b(?:i|we)\s+(?:am|are|was|were|have|had|did|do|went|met|live|lived|work|worked|need|want|bought|got|saw|said|told|pay|paid)\b|\b(?:did|do|have|had|can|could|should|would|will|am|was)\s+(?:i|we)\b"#

  static func ok(_ query: String) -> Bool {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty, q.count <= 160 else { return false }
    if matches(q, firstPerson) || matches(q, #"[^\s@]+@[^\s@]+\.[^\s@]+"#) { return false }
    return !found(q, #"\d[\d .()+-]{5,}\d"#).contains { $0.count(where: \.isNumber) >= 7 }
  }

  static func filter(_ queries: [String]) -> [String] { queries.filter(ok) }
}

/// A short follow-up read with the question before it, for when the box did not plan the search:
/// "and in euros?" is the rate question and euros.
nonisolated enum FollowUp {
  private static let stop: Set<String> = [
    "and", "but", "also", "so", "then", "ok", "okay", "what", "how", "about", "now", "today", "tonight", "currently", "current",
    "latest", "again", "it", "its", "it's", "that", "this", "these", "those", "there", "them", "they", "one", "ones", "same", "the",
    "a", "an", "of", "for", "in", "on", "at", "to", "is", "are", "was", "were", "be", "me", "my", "please", "pls", "if", "else",
    "more", "instead", "too", "any", "do", "does", "did", "you", "your", "we", "with", "right", "yet", "still", "here", "why",
    "when", "where", "which", "who", "can", "could", "would", "will", "tell", "show",
  ]

  static func standalone(_ question: String, earlier: [String]) -> String {
    guard let previous = earlier.last(where: { !$0.isBlank })?.trimmingCharacters(in: .whitespacesAndNewlines) else { return question }
    let words = question.lowercased()
      .components(separatedBy: CharacterSet.letters.union(.decimalDigits).union(CharacterSet(charactersIn: "$€£'.-")).inverted)
      .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ".'")) }.filter { !$0.isEmpty }
    let content = words.filter { !stop.contains($0) }
    let follows = matches(question, #"^\s*(and|but|also|what about|how about|what if|same|then|so)\b"#) || words.count <= 4 || content.isEmpty
    guard follows, content.count < 4 else { return question }
    let base = previous.trimmingCharacters(in: CharacterSet(charactersIn: "?.! "))
    return content.isEmpty ? base : base + " " + content.joined(separator: " ")
  }

  /// In auto, a follow-up takes the question before it to the web only when that one would have
  /// gone by itself: "and now?" must not carry a private question with it.
  static func mayBorrow(_ earlier: [String]) -> Bool {
    earlier.last { !$0.isBlank }.map(WebWords.looksFresh) ?? true
  }

  /// A question about the person themselves is not sent anywhere unless the box planned it.
  static func looksPersonal(_ q: String) -> Bool {
    matches(q, #"\b(i|i'm|im|i've|i'd|i'll|me|my|mine|myself|we|we're|our|ours|us)\b"#)
  }
}

/// What the box keeps itself, judged here when its plan did not come: coins, rates between
/// currencies, and the weather where the iPhone is, which could only be searched with the position.
nonisolated enum BoxKnows {
  private static let coin = #"\b(btc|bitcoin|eth|ether|ethereum|sol|solana|xrp|ripple|doge|dogecoin|ada|cardano|ltc|litecoin|crypto|cryptos|cryptocurrenc(y|ies))\b"#
  private static let price = #"\b(price|prices|worth|cost|trading|value|how much|doing|up|down|today|now|chart|market cap|usd|dollars?|euros?|pounds?)\b|[$€£]"#
  private static let top = #"\b(top|biggest|largest|leading)\s+(\d{1,3}\s+)?(coins?|cryptos?|crypto ?currenc(y|ies)|tokens?|altcoins?)\b"#
  private static let fiat = #"\b(eur|euros?|usd|dollars?|gbp|pounds?|sterling|ron|lei|chf|francs?|jpy|yen)\b"#
  private static let rate = #"\b(exchange rate|convert|in (euros?|dollars|pounds|lei|yen|francs))\b|\bto (eur|usd|gbp|ron|chf|jpy)\b"#
  static let weather = #"\b(weather|forecast|rain|raining|temperature|how (hot|cold|warm) is it|umbrella|sunny|snow|snowing|wind|windy|humid|humidity)\b"#
  private static let place = #"\b(?:[Ii]n|[Aa]t|[Ff]or|[Aa]round|[Nn]ear)\s+\p{Lu}[\p{L}.'-]*"#
  private static let time = #"\s(Today|Tomorrow|Tonight|This|Next|The|Now|Noon|Midnight|Monday|Tuesday|Wednesday|Thursday|Friday|Saturday|Sunday)$"#

  /// A weather question naming no place ("weather in Rome" names one).
  static func weatherHere(_ q: String) -> Bool {
    matches(q, weather) && found(q, place, sensitive: true).allSatisfy { matches($0, time) }
  }

  static func covers(_ q: String) -> Bool {
    if weatherHere(q) || matches(q, top) { return true }
    if matches(q, coin), matches(q, price) || q.split(whereSeparator: \.isWhitespace).count <= 3 { return true }
    return matches(q, rate) && matches(q, fiat)
  }
}

/// The question's own words: whether it needs the outside world, and the searches it makes when
/// the box did not write them.
nonisolated enum WebWords {
  private static let chatter = #"^(hi|hello|hey|yo|thanks|thank you|thx|ty|ok|okay|cool|nice|great|good (morning|evening|night|afternoon)|bye|goodbye|lol|haha|yes|no|yep|nope|sure|please|sorry|never mind|nevermind|got it|i see)[\s!.,]*$"#
  private static let fresh = #"\b(today|tonight|tomorrow|yesterday|latest|news|price|prices|cost|costs|weather|forecast|score|scores|results?|open now|opening hours|hours|near me|who is|who was|what is the|when is|when does|when did|how much|how many|stock|shares|exchange rate|rate|election|release|released|version|update|current|currently|now|20(2[4-9]|3[0-9])|schedule|timetable|flight|train|traffic|recipe|reviews?|compare|vs\.?|best|convert|in (usd|eur|gbp|euros?|dollars|pounds))\b"#
  private static let filler = #"^\s*(hey|hi|hello|ok|okay|so|ghost|please|pls|can you|could you|would you|will you|tell me|show me|find out|find|look up|search for|search|google|i want to know|i wonder|do you know|any idea|quick question)\b[\s,:]*"#
  private static let stop: Set<String> = [
    "what", "when", "where", "which", "that", "this", "with", "from", "about", "does", "have", "will", "there", "their", "they",
    "them", "than", "then", "your", "into", "some", "much", "many", "been", "were", "would", "could", "should",
  ]

  static func looksChatter(_ q: String) -> Bool {
    let text = q.trimmingCharacters(in: .whitespacesAndNewlines)
    return text.count < 3 || matches(text, chatter)
  }

  static func looksFresh(_ q: String) -> Bool { matches(q, fresh) && (q.contains("?") || q.count > 24) }

  /// Whether the box's model is asked what a question needs from outside: in auto, for everything
  /// that is not small talk and not plainly about the person's own life.
  static func shouldAskPlan(_ mode: ChatWebMode, _ q: String) -> Bool {
    switch mode {
    case .on: true
    case .auto: !looksChatter(q) && !(FollowUp.looksPersonal(q) && !looksFresh(q))
    case .off: false
    }
  }

  /// The question as a search: the chat filler off both ends, quotes and stray marks out.
  static func clean(_ question: String) -> String {
    var q = question.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    while let range = q.range(of: filler, options: [.regularExpression, .caseInsensitive]), !range.isEmpty { q.removeSubrange(range) }
    if let range = q.range(of: #"[\s,]*(please|pls|thanks|thank you|for me)\s*[?.!]*\s*$"#, options: [.regularExpression, .caseInsensitive]) {
      q.removeSubrange(range)
    }
    q = q.trimmingCharacters(in: CharacterSet(charactersIn: "?.!, ")).filter { !"\"“”‘’".contains($0) }
    return q.isEmpty ? question.trimmingCharacters(in: .whitespacesAndNewlines) : q
  }

  static func terms(_ q: String) -> [String] {
    var seen = Set<String>()
    return q.lowercased().components(separatedBy: CharacterSet.letters.union(.decimalDigits).inverted)
      .filter { $0.count > 3 && !stop.contains($0) && seen.insert($0).inserted }.prefix(8).map { $0 }
  }

  /// One to three searches: the question; its keywords when they are a different search (only if
  /// the first came back thin); and the question with the year when it asks about now.
  static func plan(_ question: String, year: Int) -> [(text: String, always: Bool)] {
    let first = clean(question), words = terms(first), short = words.joined(separator: " ")
    var out = [(text: first, always: true)]
    if words.count >= 2, short.count <= first.count - 8 { out.append((short, false)) }
    if looksFresh(question), !matches(question, #"\b20[2-3][0-9]\b"#) { out.append(("\(first) \(year)", true)) }
    return out
  }

  /// The subject of "who is X" or "what is X", for the encyclopedia; nil when it is not that.
  static func subject(_ question: String) -> String? {
    let q = clean(question)
    guard let head = q.range(of: #"^\s*(who|what)\s+(is|was|are|were)\s+(the\s+|a\s+|an\s+)?"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
    let rest = q[head.upperBound...].trimmingCharacters(in: .whitespaces)
    return fits(rest) ? rest : nil
  }

  /// A name of at most five words that may leave the iPhone and is not the weather's.
  static func fits(_ subject: String) -> Bool {
    (2...60).contains(subject.count) && subject.split(separator: " ").count <= 5 && QueryGuard.ok(subject)
      && !matches(subject, BoxKnows.weather) && matches(subject, #"^[\p{L}\p{N}][\p{L}\p{N} .'-]*$"#)
  }
}

/// What the box's model said a question needs from the web (`/v1/chat/plan`).
nonisolated struct ChatPlan: Sendable, Equatable {
  var search = false
  var need = ""
  var queries: [String] = []
  /// What the box keeps that answers this: its number is fresher, so nothing is searched.
  var boxHas = ""
  /// Why it planned no search although one would have helped.
  var withheld = ""
  var first: [String] { Array(queries.prefix(2)) }
  /// Kept for the second round the box may ask for.
  var spare: [String] { Array(queries.dropFirst(2)) }
}

nonisolated struct ChatPlanAnswer: Decodable, Sendable {
  /// Nil when the box could not plan; the phone then judges by the question's words.
  let plan: ChatPlan?

  private enum CodingKeys: String, CodingKey { case ok, search, need, queries, boxHas, withheld }

  init(from decoder: Decoder) throws {
    let v = try decoder.container(keyedBy: CodingKeys.self)
    guard v.flag(.ok) else {
      plan = nil
      return
    }
    let all: [String] = v.many(.queries, of: String.self).filter { !$0.isBlank }
    let kept = QueryGuard.filter(all)
    let search = v.flag(.search, or: true)
    var withheld = v.text(.withheld)
    if withheld.isBlank, search, !all.isEmpty, kept.isEmpty { withheld = "the searches it would take carry your own details" }
    plan = ChatPlan(search: search && !kept.isEmpty, need: v.text(.need), queries: kept, boxHas: v.text(.boxHas), withheld: withheld)
  }
}

/// Whether to look, and for what: Android's rules, in its order.
nonisolated struct WebDecision: Sendable, Equatable {
  var search = false
  /// The question to search, a follow-up joined to the one before it.
  var question = ""
  /// What the pages are read against.
  var need = ""
  /// Lines for the trail under the answer.
  var notes: [String] = []
  /// Searches the box planned and nobody ran yet.
  var spare: [String] = []

  static func make(mode: ChatWebMode, length: ChatAnswerLength, question: String, earlier: [String], plan: ChatPlan?) -> WebDecision {
    var out = WebDecision(question: question, need: plan?.need ?? "")
    let long = length == .long
    out.search = switch (mode, plan?.search) {
    case (.on, _): true
    case (.off, _): false
    case (.auto, true?): true
    case (.auto, false?): long && plan?.queries.isEmpty == false && plan?.withheld.isBlank == true
    case (.auto, nil): WebWords.looksFresh(question) || long
    }
    if let plan, !plan.withheld.isBlank, mode != .off { out.notes.append("no web search: \(plan.withheld)") }
    let has = plan.flatMap { $0.boxHas.isBlank ? nil : $0.boxHas } ?? (plan == nil && BoxKnows.covers(question) ? "the box's own numbers" : nil)
    if let has, out.search {
      out.search = false
      out.notes.append("no web search: the box has this (\(has))")
    }
    if plan == nil {
      out.question = FollowUp.standalone(question, earlier: earlier)
      if out.question != question { out.need = out.question }
      if mode == .auto {
        if FollowUp.looksPersonal(out.question) { out.search = false }
        if out.question != question, !FollowUp.mayBorrow(earlier) { out.search = false }
      }
    }
    if !out.search, long {
      if mode == .off { out.notes.append("web is off: the long answer draws on the box's own sources") }
      if let plan, plan.queries.isEmpty { out.notes.append("the box planned no search for this: the long answer draws on its own sources") }
    }
    return out
  }
}

import Foundation

/// A PAGE IS A STRANGER'S. Everything here reads its bytes in one pass a cut, so a page made to be
/// slow (four hundred kilobytes of an element that never closes) costs no more than any other: a
/// kind of element with no closing tag left is not looked for again. Android's WebSearch, rewritten
/// over bytes.
nonisolated struct WebPage: Sendable, Equatable {
  var title = ""
  var description = ""
  var published = ""
  var paragraphs: [String] = []

  typealias Bytes = ArraySlice<UInt8>

  private static let lt = UInt8(ascii: "<"), gt = UInt8(ascii: ">")
  private static let dropped = ["script", "style", "noscript", "svg", "iframe", "nav", "header", "footer", "aside", "form", "template", "figure"]
  private static let blocks: Set<String> = ["p", "div", "li", "h1", "h2", "h3", "h4", "h5", "h6", "tr", "td", "th", "section", "article", "blockquote", "pre", "dd", "dt"]

  init() {}

  init(html: String) {
    let page = Self.withoutComments(Array(html.utf8)[...])
    let head = page.prefix(64 * 1024)
    title = Self.elements(head, "title", max: 1).first.map { Self.clean($0.inside) } ?? ""
    for tag in Self.tags(head, "meta", max: 400) {
      let a = Self.attributes(tag)
      guard let content = a["content"] else { continue }
      switch (a["property"] ?? a["name"] ?? a["itemprop"] ?? "").lowercased() {
      case "og:description": description = Self.clean(Array(content.utf8)[...])
      case "description", "twitter:description": if description.isEmpty { description = Self.clean(Array(content.utf8)[...]) }
      case "article:published_time": published = String(content.prefix(32))
      case "datepublished", "date", "dc.date", "dc.date.issued", "pubdate", "publish-date", "og:updated_time", "article:modified_time":
        if published.isEmpty { published = String(content.prefix(32)) }
      default: break
      }
    }
    if published.isEmpty, let at = Self.find("\"datepublished\"", page, page.startIndex) {
      let rest = String(decoding: page[at...].prefix(80), as: UTF8.self).split(separator: "\"", omittingEmptySubsequences: false)
      if rest.count > 3, rest[2].trimmingCharacters(in: .whitespaces) == ":" { published = String(rest[3].prefix(32)) }
    }
    if published.isEmpty {
      published = Self.tags(page, "time", max: 200).lazy.compactMap { Self.attributes($0)["datetime"] }.first { !$0.isEmpty }.map { String($0.prefix(32)) } ?? ""
    }
    var body = Self.find("<body", page, page.startIndex).map { page[$0...] } ?? page
    if let main = Self.main(body), main.count > 400 { body = main }
    for raw in Self.splitAtBlocks(Self.without(Self.dropped, body)[...]) {
      let text = Self.clean(Self.withoutTags(raw, space: true)[...]).split(whereSeparator: \.isWhitespace).joined(separator: " ")
      guard text.count >= 40 else { continue }
      // more link than prose is a menu, not a paragraph
      let links = Self.elements(raw, "a", max: .max).reduce(0) { $0 + Self.clean($1.inside).count }
      if links * 2 <= text.count { paragraphs.append(text) }
    }
  }

  // MARK: What is worth sending

  /// About fourteen hundred characters round the paragraph with the most of the question in it.
  func excerpt(for terms: [String]) -> String {
    guard !paragraphs.isEmpty else { return description }
    let scores = paragraphs.map { p in
      let low = p.lowercased()
      return terms.count { low.contains($0) } * 10 + min(p.count, 300) / 100
    }
    let best = scores.indices.max { (scores[$0], $1) < (scores[$1], $0) } ?? 0
    var text = ""
    for p in paragraphs[best...] where text.count < 1400 { text += p + " " }
    for p in paragraphs[..<best].reversed() where text.count < 1400 { text = p + " " + text }
    text = String(text.trimmingCharacters(in: .whitespaces).prefix(1400))
    return description.isEmpty || text.contains(description.prefix(40)) ? text : String("\(description). \(text)".prefix(1400))
  }

  /// The twelve paragraphs with the most of the question in them and the first, six thousand
  /// characters at most, in the page's order. The box ranks them by meaning.
  func worthSending(for terms: [String]) -> [String] {
    guard !paragraphs.isEmpty else { return description.isEmpty ? [] : [description] }
    let scored = paragraphs.enumerated().map { i, p in
      let low = p.lowercased()
      return (index: i, score: terms.count { low.contains($0) } + (i == 0 ? 1 : 0))
    }.sorted { ($1.score, $0.index) < ($0.score, $1.index) }
    var kept: [Int] = []
    var characters = 0
    for one in scored where kept.count < 12 {
      let length = min(paragraphs[one.index].count, 1200)
      if characters + length > 6000, !kept.isEmpty { continue }
      kept.append(one.index)
      characters += length
    }
    let out = kept.sorted().map { String(paragraphs[$0].prefix(1200)) }
    return description.isEmpty || out.contains { $0.contains(description.prefix(40)) } ? out : [description] + out
  }

  // MARK: The cuts

  private static func lower(_ c: UInt8) -> UInt8 { c >= 65 && c <= 90 ? c + 32 : c }
  private static func word(_ c: UInt8) -> Bool { (lower(c) >= 97 && lower(c) <= 122) || (c >= 48 && c <= 57) || c == 95 || c >= 128 }
  private static func blank(_ c: UInt8) -> Bool { c == 32 || (c >= 9 && c <= 13) }

  /// Where the needle (given in lower case) next stands, whatever its case on the page.
  static func find(_ needle: String, _ s: Bytes, _ from: Int) -> Int? {
    let n = Array(needle.utf8)
    guard let first = n.first, from >= s.startIndex else { return nil }
    var i = from
    while i + n.count <= s.endIndex {
      if lower(s[i]) == first {
        var k = 1
        while k < n.count, lower(s[i + k]) == n[k] { k += 1 }
        if k == n.count { return i }
      }
      i += 1
    }
    return nil
  }

  private static func next(_ c: UInt8, _ s: Bytes, _ from: Int) -> Int? {
    from < s.endIndex ? s[from...].firstIndex(of: c) : nil
  }

  /// The '<' of the next "</name>".
  private static func close(_ name: String, _ s: Bytes, _ from: Int) -> Int? {
    var i = from
    while let at = find("</" + name, s, i) {
      var k = at + 2 + name.utf8.count
      while k < s.endIndex, blank(s[k]) { k += 1 }
      if k < s.endIndex, s[k] == gt { return at }
      i = at + 1
    }
    return nil
  }

  /// The name, of these, of the element that opens at a '<'.
  private static func opening(_ s: Bytes, _ i: Int, _ names: [String]) -> String? {
    names.first { name in
      let end = i + 1 + name.utf8.count
      guard end < s.endIndex, !word(s[end]) else { return false }
      return zip(s[(i + 1)..<end], name.utf8).allSatisfy { lower($0) == $1 }
    }
  }

  static func withoutComments(_ s: Bytes) -> Bytes {
    var out: [UInt8] = []
    var from = s.startIndex
    while let at = find("<!--", s, from) {
      out += s[from..<at]
      guard let end = find("-->", s, at + 4) else { return out[...] } // never closed: the rest goes
      from = end + 3
    }
    out += s[from...]
    return out[...]
  }

  static func without(_ names: [String], _ s: Bytes) -> [UInt8] {
    var dead = Set<String>()
    var out: [UInt8] = []
    var from = s.startIndex
    var at = next(lt, s, from)
    while let i = at {
      if let name = opening(s, i, names), !dead.contains(name) {
        guard let end = next(gt, s, i + 1) else { break }
        if let shut = close(name, s, end + 1), let last = next(gt, s, shut) {
          out += s[from..<i]
          out.append(32)
          from = last + 1
          at = next(lt, s, from)
          continue
        }
        dead.insert(name)
      }
      at = next(lt, s, i + 1)
    }
    return out + s[from...]
  }

  /// The inside of the first article or main that is closed.
  private static func main(_ s: Bytes) -> Bytes? {
    var dead = Set<String>()
    var at = next(lt, s, s.startIndex)
    while let i = at, dead.count < 2 {
      if let name = opening(s, i, ["article", "main"]), !dead.contains(name) {
        guard let end = next(gt, s, i + 1) else { return nil }
        if let shut = close(name, s, end + 1) { return s[(end + 1)..<shut] }
        dead.insert(name)
      }
      at = next(lt, s, i + 1)
    }
    return nil
  }

  /// A tag is a '<' with a letter, '/', '!' or '?' after it and a '>' somewhere on; "1 < 2" is text.
  static func withoutTags(_ s: Bytes, space: Bool = false) -> [UInt8] {
    var out: [UInt8] = []
    var from = s.startIndex
    var at = next(lt, s, from)
    while let i = at {
      let c = i + 1 < s.endIndex ? s[i + 1] : 32
      if (word(c) && c > 64) || c == UInt8(ascii: "/") || c == UInt8(ascii: "!") || c == UInt8(ascii: "?") {
        guard let end = next(gt, s, i + 1) else { break }
        out += s[from..<i]
        if space { out.append(32) }
        from = end + 1
        at = next(lt, s, from)
      } else {
        at = next(lt, s, i + 1)
      }
    }
    return out + s[from...]
  }

  private static func splitAtBlocks(_ s: Bytes) -> [Bytes] {
    var out: [Bytes] = []
    var from = s.startIndex
    var at = next(lt, s, from)
    while let i = at {
      var k = i + 1
      let closing = k < s.endIndex && s[k] == UInt8(ascii: "/")
      if closing { k += 1 }
      let start = k
      while k < s.endIndex, word(s[k]), k - start < 12 { k += 1 }
      let name = String(decoding: s[start..<k].map(lower), as: UTF8.self)
      if closing ? blocks.contains(name) : name == "br" || name == "hr" {
        guard let end = next(gt, s, k) else { break }
        out.append(s[from..<i])
        from = end + 1
        at = next(lt, s, from)
      } else {
        at = next(lt, s, i + 1)
      }
    }
    return out + [s[from...]]
  }

  /// Every element of a name in order, its opening tag and its inside. An opening with no closing
  /// after it ends the list.
  static func elements(_ s: Bytes, _ name: String, max: Int) -> [(tag: Bytes, inside: Bytes)] {
    var out: [(tag: Bytes, inside: Bytes)] = []
    let length = 1 + name.utf8.count
    var at = find("<" + name, s, s.startIndex)
    while let i = at, out.count < max {
      let after = i + length
      if after < s.endIndex, !word(s[after]) {
        guard let end = next(gt, s, after), let shut = close(name, s, end + 1) else { break }
        out.append((s[i...end], s[(end + 1)..<shut]))
        at = find("<" + name, s, shut)
      } else {
        at = find("<" + name, s, after)
      }
    }
    return out
  }

  private static func tags(_ s: Bytes, _ name: String, max: Int) -> [Bytes] {
    var out: [Bytes] = []
    let length = 1 + name.utf8.count
    var at = find("<" + name, s, s.startIndex)
    while let i = at, out.count < max, let end = next(gt, s, i + length) {
      if !word(s[i + length]), end - i <= 4096 { out.append(s[i...end]) }
      at = find("<" + name, s, end)
    }
    return out
  }

  /// A tag's attributes, names in lower case, the first of a repeated one kept, 64 at most.
  static func attributes(_ tag: Bytes) -> [String: String] {
    var out: [String: String] = [:]
    let n = tag.endIndex
    var i = tag.startIndex
    let slash = UInt8(ascii: "/"), equals = UInt8(ascii: "=")
    if i < n, tag[i] == lt { while i < n, !blank(tag[i]), tag[i] != gt, i == tag.startIndex || tag[i] != slash { i += 1 } }
    while i < n, out.count < 64 {
      while i < n, blank(tag[i]) || tag[i] == slash { i += 1 }
      if i >= n || tag[i] == gt { break }
      let start = i
      while i < n, !blank(tag[i]), tag[i] != equals, tag[i] != gt, tag[i] != slash { i += 1 }
      if i == start {
        i += 1
        continue
      }
      let name = String(decoding: tag[start..<i], as: UTF8.self).lowercased()
      while i < n, blank(tag[i]) { i += 1 }
      var value = ""
      if i < n, tag[i] == equals {
        i += 1
        while i < n, blank(tag[i]) { i += 1 }
        if i < n, tag[i] == UInt8(ascii: "\"") || tag[i] == UInt8(ascii: "'") {
          let end = next(tag[i], tag, i + 1) ?? n
          value = String(decoding: tag[min(i + 1, n)..<end], as: UTF8.self)
          i = min(end + 1, n)
        } else {
          let from = i
          while i < n, !blank(tag[i]), tag[i] != gt { i += 1 }
          value = String(decoding: tag[from..<i], as: UTF8.self)
        }
      }
      if out[name] == nil { out[name] = value }
    }
    return out
  }

  // MARK: Text

  private static let named: [String: String] = {
    var m = [
      "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "rsquo": "’", "lsquo": "‘", "ldquo": "“", "rdquo": "”",
      "mdash": "—", "ndash": "–", "hellip": "…", "copy": "©", "reg": "®", "trade": "™", "euro": "€", "pound": "£", "yen": "¥", "deg": "°",
      "middot": "·", "bull": "•", "laquo": "«", "raquo": "»", "szlig": "ß", "aring": "å", "Aring": "Å", "aelig": "æ", "AElig": "Æ",
      "oslash": "ø", "Oslash": "Ø", "ccedil": "ç", "Ccedil": "Ç", "ntilde": "ñ", "Ntilde": "Ñ", "times": "×", "frac12": "½",
    ]
    for (form, mark) in ["acute": "\u{301}", "grave": "\u{300}", "circ": "\u{302}", "uml": "\u{308}", "tilde": "\u{303}"] {
      for v in "aeiouyAEIOUY" { m["\(v)\(form)"] = "\(v)\(mark)".precomposedStringWithCanonicalMapping }
    }
    return m
  }()

  /// Tags out, entities decoded, runs of spaces made one.
  static func clean(_ s: Bytes) -> String {
    let text = String(decoding: withoutTags(s), as: UTF8.self)
    var out = ""
    var rest = text[...]
    while let at = rest.firstIndex(of: "&") {
      out += rest[..<at]
      let tail = rest[rest.index(after: at)...]
      if let end = tail.prefix(12).firstIndex(of: ";"), let word = entity(tail[..<end]) {
        out += word
        rest = tail[tail.index(after: end)...]
      } else {
        out += "&" // an entity we do not know stays as written
        rest = tail
      }
    }
    out += rest
    return out.split(separator: "\n", omittingEmptySubsequences: false)
      .map { $0.split { $0 == " " || $0 == "\t" || $0 == "\r" || $0 == "\u{a0}" }.joined(separator: " ") }
      .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func entity(_ e: Substring) -> String? {
    guard e.first == "#" else { return named[String(e)] }
    let digits = e.dropFirst()
    let value = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
    guard let value, value > 0, let scalar = Unicode.Scalar(value) else { return "" }
    return String(scalar)
  }
}

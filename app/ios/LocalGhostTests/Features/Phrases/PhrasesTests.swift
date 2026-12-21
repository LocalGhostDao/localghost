import Foundation
import Testing
@testable import LocalGhost

@MainActor
struct PhrasesTests {
  private static func pack() throws -> PhrasePack {
    func phrase(_ id: String, _ slots: String, _ weight: Int, _ situation: String = "CAFE", _ level: Int = 1) -> String {
      #"{"id":"\#(id)","en":"\#(id)","local":"l-\#(id)","say":"S","slots":[\#(slots)],"weight":\#(weight),"situation":"\#(situation)","level":\#(level),"forms":{"feminine":"f-\#(id)"}}"#
    }
    let m = #""MORNING""#
    let phrases = [
      phrase("hello", m, 9, "GREETINGS"), phrase("thanks", "", 7, "POLITE"), phrase("coffee", m, 7), phrase("bill", #""EVENING""#, 9),
      phrase("help", "", 10, "EMERGENCY"), phrase("milk", m, 5), phrase("sugar", m, 4), phrase("later", m, 9, "CAFE", 2),
    ].joined(separator: ",")
    return try JSONDecoder().decode(PhrasePack.self, from: Data(
      #"{"lang":"es","name":"Spanish","nativeName":"Español","countries":["ES","MX"],"lateCountries":["ES"],"phrases":[\#(phrases)]}"#.utf8
    ))
  }

  @Test func aSlotOpensWithItsGreetingThenWhatYouNeed() throws {
    let pack = try Self.pack()
    // four of level one are due, so level two joins; at the same weight coffee, which belongs to
    // the hour, comes before the thanks that are good at any
    #expect(PhraseEngine.order(pack, .morning).map(\.id) == ["hello", "later", "coffee", "thanks", "milk", "sugar"])
    #expect(!PhraseEngine.order(pack, .morning).contains { $0.id == "help" || $0.id == "bill" })
    let after = PhraseEngine.order(pack, .morning, known: ["coffee"])
    #expect(after.first?.id == "hello")
    #expect(after.contains { $0.id == "thanks" })
  }

  @Test func dinnerIsLateInMadrid() throws {
    let pack = try Self.pack()
    #expect(pack.late(in: "ES") && !pack.late(in: "MX"))
    #expect(PhraseEngine.slot(minutes: 30, late: true) == .evening)
    #expect(PhraseEngine.slot(minutes: 30, late: false) == .night)
    #expect(PhraseEngine.minutesInto(minutes: 330, late: false) == 30)
  }

  @Test func aLevelOpensOnceTheOneBelowIsMostlyKnown() throws {
    let pack = try Self.pack()
    #expect(PhraseEngine.band(pack, known: ["hello", "thanks"]) == 1)
    #expect(PhraseEngine.band(pack, known: ["hello", "thanks", "coffee", "bill"]) == 2)
  }

  private let defaults = UserDefaults(suiteName: "phrases-\(UUID().uuidString)")!

  private func model(_ box: CannedBox) throws -> PhrasesModel {
    return PhrasesModel(packs: [try Self.pack()], defaults: defaults, client: { box }, position: { HomeLocation(latitude: 40.41, longitude: -3.7) })
  }

  @Test func theCountryComesFromTheBoxUntilThePersonSays() async throws {
    let box = CannedBox(["GET /v1/geo/at?lat=40.41&lon=-3.70": #"{"country":"es"}"#])
    let model = try model(box)
    #expect(model.source == .practice)
    #expect(model.pack?.lang == "es")
    await model.locate()
    #expect(model.country == "ES")
    #expect(model.source == .box)
    #expect(defaults.string(forKey: "phrases.last-country") == "ES")
    PhrasesModel.forgetPlace(in: defaults)
    #expect(defaults.string(forKey: "phrases.last-country") == nil)
    model.choose(country: "MX")
    #expect(model.source == .chosen)
    model.look(at: "ES")
    #expect(model.source == .preview)
    model.look(at: "")
    #expect(model.country == "MX")
  }

  @Test func threeInARowMakesAPhraseKnown() throws {
    let model = try model(CannedBox())
    let card = try #require(model.drillCard())
    model.drilled(card, got: true)
    model.drilled(card, got: true)
    #expect(model.known.isEmpty)
    model.drilled(card, got: true)
    #expect(model.known == [card.id])
    #expect(model.drillCard()?.id != card.id)
  }

  @Test func everyPackInTheAppReads() {
    let packs = PhrasePack.bundled()
    #expect(packs.count == 18)
    #expect(packs.allSatisfy { !$0.phrases.isEmpty && !$0.countries.isEmpty })
    #expect(packs.allSatisfy { pack in PhraseSlot.allCases.allSatisfy { !PhraseEngine.order(pack, $0).isEmpty } })
  }
}

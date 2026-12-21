import Foundation
import Testing
@testable import LocalGhost

@MainActor
struct GalleryTests {
  private func frames(_ range: ClosedRange<Int>) -> String {
    let rows = range.map { i in
      #"{"hash":"\#(String(format: "%016x", i))","takenAt":\#(1_800_000_000 - i),"kind":"\#(i == 2 ? "video" : "photo")","bytes":10}"#
    }
    return #"{"frames":[\#(rows.joined(separator: ","))]}"#
  }

  @Test
  func pagesFollowTheCursorAndStopAtAShortPage() async {
    let box = CannedBox([
      "GET /v1/frames/list?limit=3": frames(1...3),
      "GET /v1/frames/list?limit=3&before=1799999997&before_hash=0000000000000003": frames(4...5),
    ])
    let model = GalleryModel(client: { box }, pageSize: 3)
    await model.refresh()
    #expect(model.frames.count == 3)
    #expect(model.frames[1].isVideo)
    #expect(!model.reachedEnd)
    // a cell that is not the last asks for nothing
    await model.loadMore(after: model.frames[0])
    #expect(box.calls.count == 1)
    await model.loadMore(after: model.frames[2])
    #expect(model.frames.count == 5)
    #expect(model.reachedEnd)
    await model.loadMore(after: model.frames[4])
    #expect(box.calls.count == 2)
  }

  @Test
  func anEmptyArchiveIsEmptyNotAFailure() async {
    let box = CannedBox(["GET /v1/frames/list?limit=60": #"{"frames":null}"#])
    let model = GalleryModel(client: { box })
    await model.refresh()
    #expect(model.load == .loaded)
    #expect(model.frames.isEmpty)
    #expect(model.reachedEnd)
  }

  @Test
  func aDayDecodesWithASheetThisAppDoesNotKnowAllOf() async {
    let box = CannedBox(["GET /v1/day?d=2026-12-12": """
      {"day":{"day":"2026-12-12","title":"The village","summary":"Wood for the winter.","writtenBy":"synthd","builtAt":5,
       "facts":{"photos":12,"covers":["aa","bb"],"places":["Rasovița"],"steps":12345,"sleepMin":440,"walkM":4200,
                "stays":[{"what":"not known here"}],"notes":["firewood"]}},
       "checkedIn":true,"built":false}
      """])
    let model = DayModel(date: "2026-12-12", client: { box })
    await model.refresh()
    #expect(model.day?.title == "The village")
    #expect(model.day?.facts?.covers == ["aa", "bb"])
    #expect(model.day?.counts == "12 photos · 12,345 steps · slept 7 h 20 min · walked 4.2 km")
  }

  @Test
  func aDayNotWrittenYetIsNoDay() async {
    let box = CannedBox(["GET /v1/day?d=2026-12-19": #"{"day":null,"checkedIn":false,"built":false}"#])
    let model = DayModel(date: "2026-12-19", client: { box })
    await model.refresh()
    #expect(model.load == .loaded)
    #expect(model.day == nil)
  }

  @Test
  func picturesAreFetchedOnceAndKept() async {
    let box = CannedBox()
    let images = FrameImages(client: { box })
    // not an image: nothing kept, and asked again next time
    #expect(await images.image("abcdef0123456789", size: .thumb) == nil)
    #expect(await images.image("abcdef0123456789", size: .thumb) == nil)
    #expect(box.calls.map(\.path) == [
      "/v1/frames/thumb?hash=abcdef0123456789", "/v1/frames/thumb?hash=abcdef0123456789",
    ])
  }

  @Test func aTagGoesBackWhenTheBoxDoesNotTakeIt() async throws {
    let box = CannedBox(["GET /v1/frames/search?q=beach": #"{"frames":[{"hash":"aa","tags":["sea"]}]}"#])
    let model = GalleryModel(client: { box })
    await model.search("b")
    #expect(model.found == nil)
    await model.search(" beach ")
    let frame = try #require(model.found?.first)
    model.viewing = frame
    await model.tag(frame, "Beach", add: true)
    #expect(model.viewing?.tags == ["sea"])
    #expect(model.note != nil)
    box.answer("POST /v1/frames/tag", json: #"{"ok":true}"#)
    await model.tag(frame, "Beach", add: true)
    #expect(model.found?.first?.tags == ["sea", "beach"])
    await model.tag(frame, "sea", add: false)
    #expect(model.viewing?.tags == ["beach"])
    #expect(box.calls.last?.body == #"{"action":"remove","hash":"aa","tag":"sea"}"#)
  }
}

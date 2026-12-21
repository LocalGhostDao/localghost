import Foundation
import Testing
@testable import LocalGhost

struct BoxStatusTextTests {
  @Test func nothingUnhealthyReadsAsWorking() throws {
    let status = try JSONDecoder().decode(BoxStatus.self, from: Data("""
      {"services":[{"name":"ghost.framed","state":"up","code":0},{"name":"ghost.cued","state":"up","code":1,"restarts":2},
      {"name":"ghost.new","state":"backoff","lastErr":"boom"}],
      "datastores":[{"name":"postgres","state":"failed","detail":"no"}],
      "host":{"cores":4,"load1":6,"memTotalGB":10,"memUsedGB":5,"rootFreeGB":1},"volume":{"freeGB":50,"totalGB":100}}
      """.utf8))
    let rows = BoxStatusText.rows(status)
    #expect(rows.map(\.id) == ["ghost.framed", "ghost.cued", "ghost.new", "cpu", "memory", "gpu", "system disk", "volume", "postgres"])
    #expect(rows.map(\.state) == [.working, .idle, .error, .error, .working, .error, .error, .working, .error])
    #expect(rows[1].detail == "restarted 2×")
    #expect(rows[3].history == "host.cpu")
  }

  @Test func theArchiveSaysWhatIsLeft() throws {
    let p = try JSONDecoder().decode(BoxPipeline.self, from: Data("""
      {"total":200,"photos":190,"videos":10,"atLatest":{"done":199,"total":200},"described":{"done":100,"total":200},
      "caption":{"pending":5},"describedLastHour":50,"describedLastDay":70,"etaSeconds":7200,"damaged":1}
      """.utf8))
    #expect(BoxStatusText.pipelineLine(p, missing: false) == "archive pipeline · 99% at the latest stage · 1 damaged")
    #expect(BoxStatusText.pace(p) == "50/h · 70 today · 100 left, about 2 h")
  }

  @Test func aBoxThatMarksNoRowsStillShowsAFew() throws {
    let rows = try JSONDecoder().decode([BoxDaemonRow].self, from: Data(#"[{"k":"1"},{"k":"2"},{"k":"3"},{"k":"4"},{"k":"5"},{"k":"6"}]"#.utf8))
    #expect(BoxStatusText.pick(rows, all: false).hidden == 1)
  }
}

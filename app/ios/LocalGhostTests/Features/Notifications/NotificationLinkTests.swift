import Testing
@testable import LocalGhost

struct NotificationLinkTests {
  @Test func aLinkGoesWhereTheBoxSaid() {
    func go(_ link: String, _ service: String = "", _ kind: String = "") -> NotificationLink {
      NotificationLink.resolve(link, service: service, kind: kind)
    }
    #expect(go("map:2026-09-28") == .map("2026-09-28"))
    #expect(go("map:elsewhere") == .map(""))
    #expect(go("memories:4182") == .memory(4182))
    #expect(go("memories:near") == .memories)
    #expect(go("mail:7") == .mail(7))
    #expect(go("shadow:chat:12") == .shadow("chat:12"))
    #expect(go("shadow:chat:12/../x") == .shadow(""))
    #expect(go("shadow:mail-pressure") == .shadow("mail-pressure"))
    #expect(go("", "ghost.secd", "checkin") == .checkIn)
    #expect(go("", "ghost.watchd", "message") == .status)
    #expect(go("", "ghost.framed", "message") == .nowhere)
  }
}

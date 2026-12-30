import Foundation
@testable import MainfoKit
import Testing

private let server = "0d9f5f0e-5a3b-4d2e-9b1c-6f0a3f1f2a10"
private let player = "b3a7d0c4-1e62-4f7f-8a35-90c1d2e3f405"

private func parse(_ link: String) -> AppLink? {
    AppLink.parse(URL(string: link)!)
}

struct AppLinkTests {
    @Test func aChatAndTheFeed() {
        let s = UUID(uuidString: server)!, p = UUID(uuidString: player)!
        #expect(parse("mainfo://chat?s=\(server)&p=\(player)") == .chat(server: s, player: p))
        #expect(parse("MAINFO://chat?p=\(player)&s=\(server)") == .chat(server: s, player: p))
        #expect(parse("mainfo://feed?s=\(server)") == .feed(server: s))
        #expect(parse("mainfo://home?s=\(server)") == .home(server: s))
    }

    @Test func pairingLinksFollowTheirOwnRules() {
        #expect(
            parse("mainfo://pair?u=https://a.example/x&c=abcd-2345")
                == .pair(base: URL(string: "https://a.example/x")!, code: "ABCD2345"))
        #expect(parse("mainfo://pair?u=http://a.example&c=ABCD2345") == nil)
    }

    @Test(arguments: [
        "mainfo://chat?s=\(server)",
        "mainfo://chat?p=\(player)",
        "mainfo://chat?s=1&p=\(player)",
        "mainfo://chat?s=\(server)&p=Sam",
        "mainfo://chat?s=\(server)&p=",
        "mainfo://user@chat?s=\(server)&p=\(player)",
        "mainfo://user:pass@chat?s=\(server)&p=\(player)",
        "mainfo://:pass@feed?s=\(server)",
        "mainfo://chat:80?s=\(server)&p=\(player)",
        "mainfo://chat/x?s=\(server)&p=\(player)",
        "mainfo://feed",
        "mainfo://feed?s=",
        "mainfo://feed?s=\(server)#x",
        "mainfo://home",
        "mainfo://home?s=1",
        "mainfo://home/x?s=\(server)",
        "mainfo://other?s=\(server)",
        "https://feed?s=\(server)",
        "mainfo:feed?s=\(server)",
    ])
    func anythingElseIsIgnored(link: String) {
        #expect(parse(link) == nil)
    }
}

import Foundation
@testable import MainfoKit
import Testing

private let base = URL(string: "https://a.example")!
private let empty = #"{"podium":[],"today":[],"week":[],"month":[],"all":[]}"#

private func row(_ numbers: String) -> String {
    #"{"rank":1,"player":{"uuid":"6f1c2f5e-8f0b-4c55-9d1e-2b7a4c0d9e11","name":"Alex"},\#(numbers)}"#
}

private func answer(_ all: String) -> Data {
    Data(#"{"podium":[],"today":[],"week":[],"month":[],"all":[\#(all)]}"#.utf8)
}

struct PlayTimeTests {
    private func ask(_ transport: FakeTransport) async throws -> PlayTimes {
        try await APIClient(baseURL: base, token: "t", transport: transport).playTimes()
    }

    @Test func playTimesAreAskedForWithTheToken() async throws {
        let transport = FakeTransport(200, Data(empty.utf8))
        let times = try await ask(transport)
        #expect(times.all.isEmpty)
        let request = try #require(transport.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.path == "/api/v1/playtime")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer t")
    }

    @Test func aModTooOldToCountIsNotSupported() async {
        let body = Data(#"{"error":"not_found"}"#.utf8)
        await #expect(throws: APIError.notSupported) { try await ask(FakeTransport(404, body)) }
        await #expect(throws: APIError.unauthorized) { try await ask(FakeTransport(401)) }
        await #expect(throws: APIError.server(status: 500)) { try await ask(FakeTransport(500)) }
        await #expect(throws: APIError.invalidResponse) {
            try await ask(FakeTransport(200, Data(#"{"podium":[]}"#.utf8)))
        }
    }

    @Test func fieldsThisVersionDoesNotKnowAreLeftOut() async throws {
        let body = Data(
            #"{"season":2,"podium":[],"today":[],"week":[],"month":[],"all":[\#(row(#""active":5,"afk":6,"streak":7"#))]}"#
                .utf8)
        let entry = try #require(try await ask(FakeTransport(200, body)).all.first)
        #expect(entry.active == 5 && entry.afk == 6 && entry.before == nil)
        #expect(entry.counted == 5)
    }

    @Test func theCountedTimeHasTheOlderOneInIt() async throws {
        let times = try await ask(FakeTransport(200, answer(row(#""active":5,"afk":6,"before":100"#))))
        #expect(times.all[0].counted == 105)
    }

    /// Nothing a server sends may trap the app.
    @Test func hugeNumbersStopAtTheLargestOne() async throws {
        let huge = #""active":\#(Int.max),"afk":0,"before":\#(Int.max)"#
        let low = #""active":\#(Int.min),"afk":0,"before":-1"#
        let times = try await ask(FakeTransport(200, answer(row(huge) + "," + row(low))))
        #expect(times.all.map(\.counted) == [Int.max, Int.min])
    }
}

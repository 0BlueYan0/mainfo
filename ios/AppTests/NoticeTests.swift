import Foundation
import MainfoKit
import XCTest

@testable import Mainfo

@MainActor
final class NoticeTests: XCTestCase {
    private let me = Fixtures.alex
    private let sam = Fixtures.sam
    private let kai = Fixtures.kai
    private let typed = "https://api.day.app/AbCdEf123456"

    private func off(_ methods: String = #"["bark"]"#) -> String {
        #"{"methods":\#(methods),"state":"off"}"#
    }

    private func settings(
        _ state: String = "on", url: String = "https://old.example/KeyOld", msg: Bool = true,
        followed: [Player] = []
    ) -> String {
        let people = followed.map { #"{"uuid":"\#($0.uuid)","name":"\#($0.name)"}"# }
        return #"{"methods":["bark"],"state":"\#(state)","method":"bark","url":"\#(url)","#
            + #""msg":\#(msg),"mention":true,"follow":true,"death":false,"advancement":false,"#
            + #""followed":[\#(people.joined(separator: ","))]}"#
    }

    private func notice(_ server: FakeServer, answer: String) async -> NoticeModel {
        server.reply("GET", "push", 200, answer)
        server.reply("POST", "test", 204)
        server.reply("PUT", "push", 204)
        server.reply("DELETE", "push", 204)
        let model = NoticeModel(
            client: APIClient(baseURL: Fixtures.base, token: "t", transport: server.transport { _ in }),
            language: "zh-Hant")
        await model.load()
        return model
    }

    private func body(_ request: URLRequest?) throws -> [String: Any] {
        let data = try XCTUnwrap(request?.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: Finished quests

    func testTheSwitchForQuestsShowsOnlyWithAModThatKnowsThem() async throws {
        let server = FakeServer()
        server.reply("GET", "push", 200, settings())
        let old = await notice(server, answer: settings())
        XCTAssertFalse(old.knowsQuests)

        let kinds = #","kinds":["msg","quest"],"quest":false}"#
        let server2 = FakeServer()
        let model = NoticeModel(
            client: APIClient(baseURL: Fixtures.base, token: "t", transport: server2.transport { _ in }),
            language: "en")
        XCTAssertFalse(model.knowsQuests, "not before the answer")
        server2.reply("GET", "push", 200, settings().dropLast() + kinds)
        server2.reply("PUT", "push", 204)
        await model.load()
        XCTAssertTrue(model.knowsQuests)
        XCTAssertFalse(model.settings.quest)
        model.toggle(\.quest)
        await model.saved()
        let put = try body(server2.requests("PUT", "push").last)
        XCTAssertEqual(put["quest"] as? Bool, true)

        // The mod was replaced by an older one.
        server2.reply("GET", "push", 200, settings())
        await model.load()
        XCTAssertFalse(model.knowsQuests)
    }

    // MARK: Whether there is a bell

    func testAnUnknownMethodNextToBarkStillShowsBark() async {
        let model = await notice(FakeServer(), answer: off(#"["apns","bark"]"#))
        XCTAssertTrue(model.available)
    }

    func testWithoutAUsableMethodThereIsNoBell() async {
        let model = await notice(FakeServer(), answer: off(#"["apns"]"#))
        XCTAssertFalse(model.available)
    }

    func testThereIsNoBellBeforeTheAnswerOrForAnOldMod() async {
        let server = FakeServer()
        server.reply("GET", "push", 404, #"{"error":"not_found"}"#)
        let model = NoticeModel(
            client: APIClient(baseURL: Fixtures.base, token: "t", transport: server.transport { _ in }),
            language: "en")
        XCTAssertFalse(model.available)
        await model.load()
        XCTAssertFalse(model.available)
    }

    func testAFailedQuestionKeepsWhatIsKnown() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.goOffline()
        await model.load()
        XCTAssertTrue(model.available)
        XCTAssertEqual(model.state, .on)
    }

    // MARK: The flow

    func testTheStepsFollowTheDesign() async {
        let model = await notice(FakeServer(), answer: off())
        XCTAssertEqual(model.page, .setup)
        XCTAssertEqual(model.stepState(0), .current)
        XCTAssertEqual(model.stepState(1), .waiting)
        XCTAssertEqual(model.stepState(2), .waiting)
        XCTAssertFalse(model.canTest)
        model.tookStep(0)
        XCTAssertEqual(model.stepState(0), .done)
        XCTAssertEqual(model.stepState(1), .current)
        model.tookStep(1)
        XCTAssertEqual(model.stepState(1), .done)
        XCTAssertEqual(model.stepState(2), .current)
        model.paste(typed)
        XCTAssertEqual(model.stepState(2), .done)
        XCTAssertTrue(model.canTest)
    }

    func testNothingIsTurnedOnBeforeItArrived() async throws {
        let server = FakeServer()
        let model = await notice(server, answer: off())
        model.address = " \n\(typed)/这里改成你自己的推送内容 \n"
        await model.sendTest()
        XCTAssertEqual(model.page, .sent)
        XCTAssertTrue(server.requests("PUT", "push").isEmpty)
        let test = try body(server.requests("POST", "test").last)
        XCTAssertEqual(test["url"] as? String, typed)
        XCTAssertEqual(test["language"] as? String, "zh-Hant")

        await model.arrived()
        XCTAssertEqual(model.page, .on)
        let put = try body(server.requests("PUT", "push").last)
        XCTAssertEqual(put["url"] as? String, test["url"] as? String)
        XCTAssertEqual(put["msg"] as? Bool, true)
        XCTAssertEqual(put["death"] as? Bool, false)
    }

    func testAnAddressThatCannotBeOneIsNotSent() async {
        let server = FakeServer()
        let model = await notice(server, answer: off())
        for wrong in ["api.day.app", "http://api.day.app/key", "https://api.day.app/", "https:///key", "https://api .day.app/key"] {
            model.address = wrong
            await model.sendTest()
            XCTAssertEqual(model.problem, .badAddress, wrong)
            XCTAssertEqual(model.page, .setup, wrong)
        }
        XCTAssertTrue(server.requests("POST", "test").isEmpty)
        XCTAssertEqual(model.stepState(2), .current)
        model.address = typed
        XCTAssertNil(model.problem)
    }

    /// The button on the home page of Bark copies a whole command.
    func testTheCommandBarkCopiesIsPastedAsItsAddress() async throws {
        let server = FakeServer()
        let model = await notice(server, answer: off())
        let command = "curl -X GET '\(typed)/title/body?group=example&ttl=600'"
        model.paste(command)
        XCTAssertEqual(model.address, typed)
        // Pasted with the keyboard it stays, and only the address is sent.
        model.address = command
        await model.sendTest()
        XCTAssertEqual(model.page, .sent)
        XCTAssertEqual(try body(server.requests("POST", "test").last)["url"] as? String, typed)
        await model.arrived()
        XCTAssertEqual(try body(server.requests("PUT", "push").last)["url"] as? String, typed)
    }

    func testATextWithoutAnAddressIsPastedAsItIs() async {
        let model = await notice(FakeServer(), answer: off())
        model.paste(" api.day.app\n")
        XCTAssertEqual(model.address, "api.day.app")
    }

    // MARK: Too many tests

    private func limited(_ server: FakeServer, answer: String, clock: TestClock) async -> NoticeModel {
        server.reply("GET", "push", 200, answer)
        server.reply("POST", "test", 429, #"{"error":"rate_limited"}"#, retryAfter: 40)
        server.reply("PUT", "push", 204)
        let model = NoticeModel(
            client: APIClient(baseURL: Fixtures.base, token: "t", transport: server.transport { _ in }),
            language: "en", now: { clock.now })
        await model.load()
        return model
    }

    func testTooManyTestsCountDown() async {
        let server = FakeServer()
        let clock = TestClock()
        let model = await limited(server, answer: off(), clock: clock)
        model.address = typed
        await model.sendTest()
        XCTAssertEqual(model.secondsLeft, 40)
        XCTAssertNil(model.problem)
        XCTAssertFalse(model.canTest)
        XCTAssertFalse(model.busy)
        // Neither leaving the page nor another address ends the wait.
        model.leave()
        model.address = "https://other.example/KeyOther"
        clock.advance(39)
        model.refresh()
        XCTAssertEqual(model.secondsLeft, 1)
        await model.sendTest()
        XCTAssertEqual(server.requests("POST", "test").count, 1)
        clock.advance(1)
        model.refresh()
        XCTAssertEqual(model.secondsLeft, 0)
        XCTAssertTrue(model.canTest)
        server.reply("POST", "test", 204)
        await model.sendTest()
        XCTAssertEqual(model.page, .sent)
    }

    func testTheLimitKeepsThePageOfTheTestBefore() async throws {
        let server = FakeServer()
        let model = await limited(server, answer: off(), clock: TestClock())
        server.reply("POST", "test", 204)
        model.address = typed
        await model.sendTest()
        server.reply("POST", "test", 429, retryAfter: 40)
        await model.sendTest()
        XCTAssertEqual(model.page, .sent)
        XCTAssertEqual(model.secondsLeft, 40)
        await model.arrived()
        XCTAssertEqual(model.page, .on)
        XCTAssertEqual(try body(server.requests("PUT", "push").last)["url"] as? String, typed)
    }

    func testTheRowOfAnotherTestCountsDownToo() async {
        let server = FakeServer()
        let model = await limited(server, answer: settings(), clock: TestClock())
        await model.sendTest()
        XCTAssertEqual(model.page, .on)
        XCTAssertFalse(model.rowSent)
        XCTAssertFalse(model.canRepeatTest)
        XCTAssertNil(model.problem)
    }

    func testALimitThatDoesNotSayHowLongIsAFailure() async {
        let server = FakeServer()
        let model = await limited(server, answer: off(), clock: TestClock())
        server.reply("POST", "test", 429)
        model.address = typed
        await model.sendTest()
        XCTAssertEqual(model.problem, .testFailed)
        XCTAssertTrue(model.canTest)
    }

    func testARefusedTestSaysSo() async {
        let server = FakeServer()
        let model = await notice(server, answer: off())
        server.reply("POST", "test", 502, #"{"error":"push_failed"}"#)
        model.address = typed
        await model.sendTest()
        XCTAssertEqual(model.problem, .testFailed)
        XCTAssertEqual(model.page, .setup)
        XCTAssertFalse(model.busy)
        server.reply("POST", "test", 400, #"{"error":"bad_url"}"#)
        await model.sendTest()
        XCTAssertEqual(model.problem, .badAddress)
    }

    func testAnotherTestOfTheSameAddressStaysOnThePage() async throws {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        let pauses = Pauses()
        model.pause = { try await pauses.pause($0) }
        await model.sendTest()
        XCTAssertEqual(model.page, .on)
        XCTAssertTrue(model.rowSent)
        XCTAssertNil(try body(server.requests("POST", "test").last)["url"])
        await waitFor("the three seconds") { pauses.durations == [.seconds(3)] }
        pauses.end()
        await waitFor("the row to go back") { !model.rowSent }
    }

    func testLeavingAChangeOfAddressKeepsTheOldOne() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        model.changeAddress()
        XCTAssertEqual(model.page, .edit)
        XCTAssertEqual(model.address, "")
        model.address = typed
        await model.sendTest()
        XCTAssertEqual(model.page, .sent)
        XCTAssertFalse(model.back(), "leaves the change, not the page")
        XCTAssertEqual(model.page, .on)
        XCTAssertTrue(server.requests("PUT", "push").isEmpty)
        XCTAssertTrue(model.back())
    }

    func testAnAnswerForAScreenThatWasLeftIsDropped() async {
        let server = FakeServer()
        let model = await notice(server, answer: off())
        model.address = typed
        server.hold("POST")
        let sending = Task { await model.sendTest() }
        await waitFor("the test") { !server.requests("POST", "test").isEmpty }
        XCTAssertTrue(model.busy)
        model.leave()
        XCTAssertFalse(model.busy)
        server.release()
        await sending.value
        XCTAssertEqual(model.page, .setup)
    }

    func testAnAddressThatStoppedWorkingIsShown() async throws {
        let server = FakeServer()
        let model = await notice(server, answer: settings("failed"))
        XCTAssertEqual(model.page, .bad)
        XCTAssertEqual(model.address, "https://old.example/KeyOld")
        XCTAssertTrue(model.addressMarked)
        model.address = typed
        XCTAssertFalse(model.addressMarked)
        await model.sendTest()
        XCTAssertEqual(model.page, .sent)
        await model.arrived()
        XCTAssertEqual(model.page, .on)
        XCTAssertEqual(try body(server.requests("PUT", "push").last)["url"] as? String, typed)
    }

    func testASaveThatFailsAfterTheTestStaysThere() async {
        let server = FakeServer()
        let model = await notice(server, answer: off())
        model.address = typed
        await model.sendTest()
        server.reply("PUT", "push", 500)
        await model.arrived()
        XCTAssertEqual(model.page, .sent)
        XCTAssertEqual(model.problem, .notSaved)
    }

    // MARK: Switches

    func testASwitchThatIsNotSavedJumpsBack() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.reply("PUT", "push", 500)
        model.toggle(\.death)
        XCTAssertTrue(model.settings.death, "moves at once")
        await model.saved()
        XCTAssertFalse(model.settings.death)
        XCTAssertEqual(model.problem, .notSaved)
    }

    func testSwitchesInARowEndAsTheServerDoes() async throws {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.hold("PUT")
        model.toggle(\.death)
        await waitFor("the first save") { server.requests("PUT", "push").count == 1 }
        model.toggle(\.death)
        model.toggle(\.msg)
        // Long enough for a save that does not wait its turn to go out.
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(server.requests("PUT", "push").count, 1, "one after the other")
        server.release()
        await model.saved()
        let put = try body(server.requests("PUT", "push").last)
        XCTAssertEqual(put["death"] as? Bool, false)
        XCTAssertEqual(put["msg"] as? Bool, false)
        XCTAssertNil(put["url"])
        XCTAssertFalse(model.settings.death)
        XCTAssertFalse(model.settings.msg)
    }

    func testAnOlderAnswerDoesNotUndoASwitch() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.hold("GET")
        let loading = Task { await model.load() }
        await waitFor("the question") { server.requests("GET", "push").count == 2 }
        model.toggle(\.death)
        await model.saved()
        server.release()
        await loading.value
        XCTAssertTrue(model.settings.death)
    }

    func testTurningOffDeletesAndForgetsTheAddress() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings(followed: [sam]))
        await model.turnOff()
        XCTAssertEqual(server.requests("DELETE", "push").count, 1)
        XCTAssertEqual(model.page, .setup)
        XCTAssertEqual(model.address, "")
        XCTAssertEqual(model.settings, PushSettings())
        XCTAssertEqual(model.stepState(0), .current)
    }

    func testTurningOffThatFailsStaysOn() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.reply("DELETE", "push", 500)
        await model.turnOff()
        XCTAssertEqual(model.page, .on)
        XCTAssertEqual(model.problem, .notSaved)
    }

    func testAtMostFiftyPlayersAreFollowed() async throws {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        let crowd = (0..<60).map { Fixtures.player(UUID().uuidString, "P\($0)") }
        model.follow(crowd)
        await model.saved()
        XCTAssertEqual(model.settings.followed.count, 50)
        XCTAssertEqual((try body(server.requests("PUT", "push").last)["followed"] as? [Any])?.count, 50)
        let before = server.requests("PUT", "push").count
        model.follow(model.settings.followed)
        await model.saved()
        XCTAssertEqual(server.requests("PUT", "push").count, before, "nothing changed")
    }

    // MARK: Answers that are lost

    /// The settings as the server has them after a change that came through.
    private func withDeath() -> String {
        settings().replacingOccurrences(of: #""death":false"#, with: #""death":true"#)
    }

    func testASwitchThatArrivedThoughItsAnswerDidNot() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.reply("PUT", "push", 504)
        server.reply("GET", "push", 200, withDeath())
        model.toggle(\.death)
        await model.saved()
        XCTAssertTrue(model.settings.death)
        XCTAssertNil(model.problem)
    }

    func testAnAddressThatArrivedThoughItsAnswerDidNot() async {
        let server = FakeServer()
        let model = await notice(server, answer: off())
        model.address = "\(typed)/words"
        await model.sendTest()
        server.reply("PUT", "push", 504)
        // The server keeps the address without the words behind the key.
        server.reply("GET", "push", 200, settings(url: typed))
        await model.arrived()
        XCTAssertEqual(model.page, .on)
        XCTAssertNil(model.problem)
    }

    func testAChangeOfAddressThatDidNotArriveIsNotTakenForSaved() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        model.changeAddress()
        model.address = typed
        await model.sendTest()
        server.reply("PUT", "push", 504)
        await model.arrived()
        XCTAssertEqual(model.page, .sent)
        XCTAssertEqual(model.problem, .notSaved)
    }

    func testTurningOffThatArrivedThoughItsAnswerDidNot() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.reply("DELETE", "push", 504)
        server.reply("GET", "push", 200, off())
        await model.turnOff()
        XCTAssertEqual(model.page, .setup)
        XCTAssertNil(model.problem)
    }

    /// A lost answer must not take back what was switched after it.
    func testALostAnswerLeavesLaterSwitchesAlone() async throws {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.reply("PUT", "push", 504)
        server.hold("PUT")
        model.toggle(\.death)
        await waitFor("the first save") { server.requests("PUT", "push").count == 1 }
        model.toggle(\.msg)
        server.reply("GET", "push", 200, withDeath())
        server.release()
        await waitFor("the second save") { server.requests("PUT", "push").count == 2 }
        let put = try body(server.requests("PUT", "push").last)
        XCTAssertEqual(put["death"] as? Bool, true)
        XCTAssertEqual(put["msg"] as? Bool, false)
        await model.saved()
    }

    // MARK: Nobody knows what the server has

    /// The first save gets no answer, and neither does any question after it. `later` is what the
    /// saves after it get, and `kept` whether the server stored those without an answer.
    private func checkDoubt(
        _ what: String, later: Int, kept: Bool,
        _ switches: [WritableKeyPath<PushSettings, Bool>],
        afterwards: [WritableKeyPath<PushSettings, Bool>] = []
    ) async throws {
        let label = "\(what), later \(later), kept \(kept)"
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.reply("GET", "push", 504)
        server.reply("PUT", "push", 504)
        server.hold("PUT")
        for (index, key) in switches.enumerated() {
            model.toggle(key)
            if index == 0 { await waitFor("the first save") { server.requests("PUT", "push").count == 1 } }
        }
        // The held save has its answer already.
        server.reply("PUT", "push", later)
        server.release()
        await model.saved()
        for key in afterwards { model.toggle(key) }
        await model.saved()

        let puts = server.requests("PUT", "push")
        var stored = PushSettings()
        for (index, put) in puts.enumerated() where kept || (index > 0 && later == 204) {
            let sent = try body(put)
            stored.death = try XCTUnwrap(sent["death"] as? Bool)
            stored.msg = try XCTUnwrap(sent["msg"] as? Bool)
        }
        let same = model.settings.death == stored.death && model.settings.msg == stored.msg
        XCTAssertTrue(same || model.problem == .notSaved, "differs without saying so: \(label)")
        if later == 204 && puts.count > 1 {
            XCTAssertTrue(same, label)
            XCTAssertNil(model.problem, label)
        }
        // What may differ from the server is sent, even if it looks the same as before.
        if !switches.dropFirst().isEmpty || !afterwards.isEmpty {
            XCTAssertGreaterThan(puts.count, 1, label)
        }
    }

    func testSwitchesWhileNobodyKnowsWhatTheServerHas() async throws {
        for later in [204, 504] {
            for kept in [true, false] {
                try await checkDoubt("one", later: later, kept: kept, [\.death])
                try await checkDoubt("one twice", later: later, kept: kept, [\.death, \.death])
                try await checkDoubt("two", later: later, kept: kept, [\.death, \.msg])
                try await checkDoubt(
                    "again after the failure", later: later, kept: kept, [\.death],
                    afterwards: [\.death])
                try await checkDoubt(
                    "on and off after the failure", later: later, kept: kept, [\.death],
                    afterwards: [\.death, \.death])
            }
        }
    }

    func testTheDoubtIsShownUntilTheServerAnswers() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        server.reply("PUT", "push", 504)
        server.reply("GET", "push", 504)
        model.toggle(\.death)
        await model.saved()
        model.leave()
        XCTAssertEqual(model.problem, .notSaved, "still unknown after the page was left")
        server.reply("GET", "push", 200, settings())
        await model.load()
        XCTAssertNil(model.problem)
        // Known again, so what is the same is not sent.
        model.toggle(\.death)
        model.toggle(\.death)
        await model.saved()
        XCTAssertEqual(server.requests("PUT", "push").count, 1)
    }

    /// `answer` is what the server says once it can be reached, with the page still open.
    private func problemAfter(
        _ answer: String, from first: String? = nil, _ change: (NoticeModel) async -> Void
    ) async -> NoticeProblem? {
        let server = FakeServer()
        let model = await notice(server, answer: first ?? settings())
        for method in ["GET", "PUT", "DELETE"] { server.reply(method, "push", 504) }
        await change(model)
        await model.saved()
        XCTAssertEqual(model.problem, .notSaved)
        server.reply("GET", "push", 200, answer)
        await model.load()
        return model.problem
    }

    func testAChangeThatWasSavedAfterAllIsNoLongerAProblem() async {
        let death = await problemAfter(withDeath()) { $0.toggle(\.death) }
        XCTAssertNil(death)
        let turnedOff = await problemAfter(off()) { await $0.turnOff() }
        XCTAssertNil(turnedOff)
        let address = typed
        let arrived = await problemAfter(settings(url: typed), from: off()) {
            $0.address = address
            await $0.sendTest()
            await $0.arrived()
        }
        XCTAssertNil(arrived)
    }

    func testAChangeThatWasNotSavedStaysAProblem() async {
        let death = await problemAfter(settings()) { $0.toggle(\.death) }
        XCTAssertEqual(death, .notSaved)
        // Off is what was wanted last, though the first change got through.
        let back = await problemAfter(withDeath()) {
            $0.toggle(\.death)
            await $0.saved()
            $0.toggle(\.death)
            $0.toggle(\.death)
        }
        XCTAssertEqual(back, .notSaved)
        let turnedOff = await problemAfter(settings()) { await $0.turnOff() }
        XCTAssertEqual(turnedOff, .notSaved)
        let address = typed
        let arrived = await problemAfter(settings()) {
            $0.changeAddress()
            $0.address = address
            await $0.sendTest()
            await $0.arrived()
        }
        XCTAssertEqual(arrived, .notSaved, "the server still has the old address")
    }

    /// On the page that asks whether the test arrived, after yes was said and nothing answered.
    private func unansweredYes(_ server: FakeServer, from first: String) async -> NoticeModel {
        let model = await notice(server, answer: first)
        if model.page == .on { model.changeAddress() }
        model.address = typed
        await model.sendTest()
        for method in ["GET", "PUT"] { server.reply(method, "push", 504) }
        await model.arrived()
        XCTAssertEqual(model.page, .sent)
        XCTAssertEqual(model.problem, .notSaved)
        return model
    }

    func testANewAddressThatWasSavedAfterAllLeadsToTheSettings() async {
        let server = FakeServer()
        let model = await unansweredYes(server, from: off())
        server.reply("GET", "push", 200, settings(url: typed))
        await model.load()
        XCTAssertEqual(model.page, .on)
        XCTAssertNil(model.problem)
        XCTAssertEqual(model.address, "")
    }

    func testAChangedAddressThatWasSavedAfterAllLeadsToTheSettings() async {
        let server = FakeServer()
        let model = await unansweredYes(server, from: settings())
        server.reply("GET", "push", 200, settings(url: typed))
        await model.load()
        XCTAssertEqual(model.page, .on)
        XCTAssertNil(model.problem)
        XCTAssertEqual(model.address, "")
    }

    func testAnAddressThatWasNotSavedStaysOnItsPage() async {
        for first in [off(), settings()] {
            let server = FakeServer()
            let model = await unansweredYes(server, from: first)
            server.reply("GET", "push", 200, first)
            await model.load()
            XCTAssertEqual(model.page, .sent)
            XCTAssertEqual(model.problem, .notSaved)
        }
    }

    /// The answer belongs to a page that was left, and must not move the one that is open now.
    func testALateYesDoesNotMoveAnotherPage() async {
        let server = FakeServer()
        let model = await unansweredYes(server, from: settings())
        XCTAssertFalse(model.back())
        model.changeAddress()
        let other = "https://other.example/KeyOther"
        model.address = other
        server.reply("GET", "push", 200, settings(url: typed))
        await model.load()
        XCTAssertEqual(model.page, .edit)
        XCTAssertEqual(model.address, other)
        await model.sendTest()
        await model.load()
        XCTAssertEqual(model.page, .sent)
        XCTAssertEqual(model.address, other)
    }

    /// Nor does the answer about a switch from before.
    func testASwitchThatWasSavedAfterAllDoesNotMoveThePage() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings())
        for method in ["GET", "PUT"] { server.reply(method, "push", 504) }
        server.hold("PUT")
        model.toggle(\.death)
        await waitFor("the save") { server.requests("PUT", "push").count == 1 }
        model.changeAddress()
        model.address = typed
        await model.sendTest()
        server.release()
        await model.saved()
        XCTAssertEqual(model.problem, .notSaved)
        server.reply("GET", "push", 200, withDeath())
        await model.load()
        XCTAssertNil(model.problem)
        XCTAssertEqual(model.page, .sent)
        XCTAssertEqual(model.address, typed)
    }

    func testAnUnansweredSaveOfTheSameAddressIsNotTakenForSaved() async {
        let server = FakeServer()
        let model = await notice(server, answer: settings(url: typed))
        model.changeAddress()
        model.address = typed
        await model.sendTest()
        server.reply("PUT", "push", 504)
        server.reply("GET", "push", 504)
        await model.arrived()
        XCTAssertEqual(model.page, .sent)
        XCTAssertEqual(model.problem, .notSaved)
    }

    // MARK: Asking again

    func testAFirstQuestionThatFailsIsAskedAgain() async {
        let server = FakeServer()
        server.reply("GET", "push", 500)
        let model = NoticeModel(
            client: APIClient(baseURL: Fixtures.base, token: "t", transport: server.transport { _ in }),
            language: "en")
        let pauses = Pauses()
        model.pause = { try await pauses.pause($0) }
        let loading = Task { await model.load() }
        await waitFor("the first wait") { pauses.durations.count == 1 }
        server.reply("GET", "push", 200, off())
        pauses.end()
        await loading.value
        XCTAssertTrue(model.available)
        XCTAssertEqual(server.requests("GET", "push").count, 2)
    }

    func testAQuestionIsAskedThreeTimesAtMost() async {
        let server = FakeServer()
        server.reply("GET", "push", 500)
        let model = NoticeModel(
            client: APIClient(baseURL: Fixtures.base, token: "t", transport: server.transport { _ in }),
            language: "en")
        model.pause = { _ in }
        await model.load()
        XCTAssertEqual(server.requests("GET", "push").count, 3)
        XCTAssertFalse(model.available)
    }

    // MARK: A chat that waits for a name

    private func take(
        _ pending: PendingChat, online: [Player] = [], events: [ServerEvent] = [],
        link: LinkState = .online, elsewhere: Bool = false
    ) -> Player? {
        pending.take(online: online, events: events, me: me, link: link, elsewhere: elsewhere)
    }

    func testAWaitingChatOpensOnceTheNameIsThere() {
        let pending = PendingChat()
        pending.ask(sam.uuid)
        XCTAssertNil(take(pending, link: .connecting))
        XCTAssertEqual(take(pending, online: [sam]), sam)
        XCTAssertNil(take(pending, online: [sam]), "only once")
    }

    func testANameNotFoundAfterLoadingIsNoLongerWaitedFor() async {
        let pending = PendingChat()
        let pauses = Pauses()
        pending.pause = { try await pauses.pause($0) }
        pending.ask(sam.uuid)
        let waiting = Task { await pending.expire() }
        await waitFor("the wait") { pauses.durations == [PendingChat.patience] }
        pauses.end()
        await waiting.value
        XCTAssertNil(take(pending, online: [sam]))
    }

    /// The wait of an earlier tap must not end that of a later one.
    func testALaterTapWaitsItsOwnTime() async {
        let pending = PendingChat()
        let pauses = Pauses()
        pending.pause = { try await pauses.pause($0) }
        pending.ask(sam.uuid)
        let waiting = Task { await pending.expire() }
        await waitFor("the wait") { pauses.durations.count == 1 }
        pending.ask(sam.uuid)
        pauses.end()
        await waiting.value
        XCTAssertEqual(take(pending, online: [sam]), sam)
    }

    func testAChatIsNotOpenedOnceThePersonDoesSomethingElse() {
        let pending = PendingChat()
        pending.ask(sam.uuid)
        XCTAssertNil(take(pending, elsewhere: true), "a menu, the players or pairing is open")
        XCTAssertNil(take(pending, online: [sam]))
        pending.ask(sam.uuid)
        pending.cancel()
        XCTAssertNil(take(pending, online: [sam]), "another screen was opened")
    }

    func testAKnownNameOpensOutOfReach() {
        let pending = PendingChat()
        pending.ask(kai.uuid)
        let events = [Fixtures.msg(1, from: me, to: kai)]
        XCTAssertEqual(take(pending, events: events, link: .offline), kai)
    }

    func testAChatIsNotWaitedForOnceTheServerIsLost() {
        let pending = PendingChat()
        pending.ask(sam.uuid)
        XCTAssertNil(take(pending, link: .connecting))
        XCTAssertNil(take(pending, link: .offline))
        XCTAssertNil(take(pending, online: [sam]))
    }

    /// Back from the background the link may still say offline, from before the app went away.
    func testAnOfflineFromBeforeTheTapIsNotCounted() {
        let pending = PendingChat()
        pending.ask(sam.uuid)
        XCTAssertNil(take(pending, link: .offline))
        XCTAssertNil(take(pending, link: .connecting))
        XCTAssertEqual(take(pending, online: [sam]), sam)
        // The next tap starts over.
        let start = ContinuousClock.now
        var time = start
        pending.now = { time }
        pending.ask(sam.uuid)
        XCTAssertNil(take(pending, link: .offline))
        time = start + .seconds(14)
        XCTAssertEqual(take(pending, online: [sam]), sam, "within the time")
        pending.ask(sam.uuid)
        XCTAssertNil(take(pending, link: .offline))
        time += .seconds(16)
        XCTAssertNil(take(pending, online: [sam]), "too late")
    }

    /// Out of reach at the tap and for long after it: the chat must not open by itself later.
    func testAServerReachedTooLateOpensNoChat() {
        let pending = PendingChat()
        let start = ContinuousClock.now
        var time = start
        pending.now = { time }
        pending.ask(sam.uuid)
        for second in [0, 4, 8, 12] {
            time = start + .seconds(second)
            XCTAssertNil(take(pending, link: .offline))
        }
        time = start + .seconds(16)
        XCTAssertNil(take(pending, online: [sam]))
        XCTAssertNil(pending.peer, "given up")
    }

    /// Neither the app coming back, the connection nor new events give it more time.
    func testNothingStartsTheTimeAgain() {
        let pending = PendingChat()
        let start = ContinuousClock.now
        var time = start
        pending.now = { time }
        pending.ask(sam.uuid)
        XCTAssertNil(take(pending, link: .offline))
        time = start + .seconds(10)
        XCTAssertNil(take(pending, link: .connecting))
        time = start + .seconds(13)
        XCTAssertNil(take(pending, link: .online))
        time = start + .seconds(14)
        XCTAssertNil(take(pending, events: [Fixtures.msg(1, from: kai, to: me)]))
        time = start + .seconds(16)
        XCTAssertNil(take(pending, online: [sam]))
    }

    func testEveryTapHasItsOwnTime() {
        let pending = PendingChat()
        let start = ContinuousClock.now
        var time = start
        pending.now = { time }
        pending.ask(kai.uuid)
        XCTAssertNil(take(pending, link: .offline))
        time = start + .seconds(10)
        pending.ask(sam.uuid)
        XCTAssertNil(take(pending, link: .offline))
        time = start + .seconds(24)
        XCTAssertEqual(take(pending, online: [kai, sam]), sam, "14 seconds after its own tap")
        pending.ask(sam.uuid)
        time = start + .seconds(40)
        XCTAssertNil(take(pending, online: [sam]), "16 seconds after its own tap")
    }

    func testAChatIsNotWaitedForByADeviceTurnedAway() {
        let pending = PendingChat()
        pending.ask(sam.uuid)
        XCTAssertNil(take(pending, link: .needsPairing))
        XCTAssertNil(take(pending, online: [sam]))
    }

    // MARK: Who can be followed

    func testTheListHasThoseOnlineThenThoseSeenThenTheRestChosen() {
        let noah = Fixtures.player(UUID().uuidString, "Noah")
        let gone = Fixtures.player(UUID().uuidString, "Gone")
        let events = [
            Fixtures.msg(1, from: me, to: noah),
            Fixtures.event(2),
            Fixtures.msg(3, from: kai, to: me),
        ]
        let list = FollowList(online: [me, sam], events: events, chosen: [gone, sam], me: me)
        XCTAssertEqual(list.online, [sam])
        XCTAssertEqual(list.recent, [kai, noah, gone])
    }

    func testOnlyThirtyWereSeenRecently() {
        let events = (1...40).map { seq in
            Fixtures.msg(Int64(seq), from: Fixtures.player(UUID().uuidString, "P\(seq)"), to: me)
        }
        let list = FollowList(online: [], events: events, chosen: [], me: me)
        XCTAssertEqual(list.recent.count, 30)
        XCTAssertEqual(list.recent.first?.name, "P40")
    }

    func testTheLanguageIsThatOfTheApp() {
        XCTAssertEqual(NoticeModel.language(["zh-Hant"]), "zh-Hant")
        XCTAssertEqual(NoticeModel.language(["en"]), "en")
        XCTAssertEqual(NoticeModel.language([]), "en")
    }

    // MARK: Tapped notifications

    private let first = UUID(uuidString: Fixtures.serverID)!
    private let second = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    /// Two saved servers, the first on screen.
    private func store(_ server: FakeServer) throws -> ServerStore {
        let folder = temporaryFolder()
        let tokens = MemoryTokenStore()
        let saved = [first, second].map {
            SavedServer(id: $0, name: "S", address: Fixtures.base, player: me)
        }
        for server in saved { tokens.set("t", for: server.id) }
        try JSONEncoder().encode(ServerStore.Saved(servers: saved, selected: first))
            .write(to: folder.appending(path: "servers.json"))
        return ServerStore(directory: folder, tokens: tokens) { server.transport($0) }
    }

    private func link(_ text: String) -> AppLink { AppLink.parse(URL(string: text)!)! }

    func testAChatLinkShowsItsServer() throws {
        let server = FakeServer()
        let store = try store(server)
        store.follow(link("mainfo://chat?s=\(second)&p=\(sam.uuid)"))
        XCTAssertEqual(store.model?.server.id, second)
        XCTAssertNil(store.takeLink(for: first), "not for the other server")
        XCTAssertEqual(store.takeLink(for: second), .chat(sam.uuid))
        XCTAssertNil(store.takeLink(for: second), "only once")
        XCTAssertTrue(server.requests.isEmpty, "a link sends nothing")
    }

    func testAFeedLinkOfTheServerOnScreen() throws {
        let store = try store(FakeServer())
        store.follow(link("mainfo://feed?s=\(first)"))
        XCTAssertEqual(store.takeLink(for: first), .feed)
    }

    func testAHomeLinkShowsItsServer() throws {
        let store = try store(FakeServer())
        store.follow(link("mainfo://home?s=\(second)"))
        XCTAssertEqual(store.model?.server.id, second)
        XCTAssertEqual(store.takeLink(for: second), .home)
    }

    func testALinkOfARemovedServerIsIgnored() throws {
        let store = try store(FakeServer())
        for page in ["feed", "home"] {
            store.follow(link("mainfo://\(page)?s=\(UUID())"))
            XCTAssertNil(store.linked)
            XCTAssertEqual(store.model?.server.id, first)
        }
    }

    func testPairingIsNotInterrupted() throws {
        let store = try store(FakeServer())
        store.pairing = PairPrefill()
        store.follow(link("mainfo://chat?s=\(second)&p=\(sam.uuid)"))
        store.follow(link("mainfo://home?s=\(second)"))
        XCTAssertNil(store.linked)
        XCTAssertEqual(store.model?.server.id, first)
    }

    func testAPairingLinkOnlyFillsTheForm() throws {
        let server = FakeServer()
        let store = try store(server)
        store.follow(link("mainfo://pair?u=https%3A%2F%2Fa.example&c=ABCD2345"))
        XCTAssertEqual(store.pairing?.code, "ABCD2345")
        XCTAssertTrue(server.requests.isEmpty)
    }

    /// The settings of one server never show up with another.
    func testEveryServerHasItsOwnSettings() throws {
        let store = try store(FakeServer())
        let one = try XCTUnwrap(store.notice)
        one.address = typed
        store.select(second)
        let two = try XCTUnwrap(store.notice)
        XCTAssertFalse(one === two)
        XCTAssertEqual(two.address, "")
        store.select(first)
        XCTAssertTrue(store.notice === one)
    }

    func testPairingAgainStartsWithNewSettings() async throws {
        let server = FakeServer()
        let store = try store(server)
        let before = try XCTUnwrap(store.notice)
        before.address = typed
        server.reply("POST", "pair", 200, Fixtures.pairResponse(token: "new", player: me))
        try await store.pair(base: Fixtures.base, code: "ABCD2345", deviceName: "Test phone")
        let after = try XCTUnwrap(store.notice)
        XCTAssertFalse(after === before)
        XCTAssertEqual(after.address, "")
    }

    /// A link closes the list of players to follow, which must not send what was not finished.
    func testAListClosedByALinkIsNotSaved() async throws {
        let server = FakeServer()
        server.reply("GET", "push", 200, settings())
        server.reply("PUT", "push", 204)
        let store = try store(server)
        let model = try XCTUnwrap(store.notice)
        await model.load()
        let visit = model.visit
        store.follow(link("mainfo://feed?s=\(first)"))
        model.follow([sam], since: visit)
        await model.saved()
        XCTAssertTrue(server.requests("PUT", "push").isEmpty)
        model.follow([sam], since: model.visit)
        await model.saved()
        XCTAssertEqual(server.requests("PUT", "push").count, 1)
    }

    func testTheNameOfTheOtherPlayerComesFromThePhone() {
        let events = [Fixtures.msg(1, from: me, to: kai)]
        XCTAssertEqual(LinkedPlayer.find(kai.uuid, online: [], events: events, me: me), kai)
        XCTAssertEqual(LinkedPlayer.find(sam.uuid, online: [sam], events: [], me: me), sam)
        XCTAssertNil(LinkedPlayer.find(sam.uuid, online: [], events: events, me: me))
        XCTAssertNil(LinkedPlayer.find(me.uuid, online: [me], events: events, me: me))
    }

    // MARK: Apple

    private let topic = AppleTopic(topic: "app.ccysoft.mainfo", environment: "production")
    private let device = Data(repeating: 7, count: 32)
    private let serverID = UUID(uuidString: Fixtures.serverID)!

    private struct Rig {
        let model: NoticeModel
        let server: FakeServer
        let keys: MemoryNoticeKeys
        let permission: FakePermission
        let registration: PushRegistration
        let pauses: Pauses
    }

    private var hex: String { device.map { String(format: "%02x", $0) }.joined() }
    private var tokenHash: String { AppleAddress(token: device, key: NoticeKey.make()).tokenHash }

    /// What a server with a key for Apple answers. `method` is left out while off.
    private func answer(
        _ state: String = "off", method: String? = nil, methods: String = #"["bark","apns"]"#,
        topic: String = "app.ccysoft.mainfo", environment: String? = "production",
        hash: String? = nil
    ) -> String {
        var text = #"{"methods":\#(methods),"state":"\#(state)""#
        if let environment {
            text += #","apns":{"topic":"\#(topic)","environment":"\#(environment)"}"#
        }
        guard state != "off" else { return text + "}" }
        let method = method ?? "apns"
        text += #","method":"\#(method)""#
        if method == "bark" { text += #","url":"https://old.example/KeyOld""# }
        if method == "apns" { text += #","tokenHash":"\#(hash ?? tokenHash)""# }
        return text + #","kinds":["quest"],"msg":false,"mention":true,"follow":true,"death":false,"#
            + #""advancement":true,"quest":false,"followed":[{"uuid":"\#(sam.uuid)","name":"Sam"}]}"#
    }

    private func rig(
        _ answer: String, allowed: NoticeAllowed = .allowed, asked: NoticeAllowed = .allowed,
        clock: TestClock? = nil, built: Bool = true
    ) async -> Rig {
        let server = FakeServer()
        server.reply("GET", "push", 200, answer)
        server.reply("POST", "test", 204)
        server.reply("PUT", "push", 204)
        server.reply("DELETE", "push", 204)
        let permission = FakePermission(allowed, answer: asked)
        let token = device
        weak var made: PushRegistration?
        let registration = PushRegistration(topic: topic) { made?.received(token) }
        registration.permission = permission
        made = registration
        let keys = MemoryNoticeKeys()
        let pauses = Pauses()
        let time = clock ?? TestClock()
        let model = NoticeModel(
            client: APIClient(baseURL: Fixtures.base, token: "t", transport: server.transport { _ in }),
            language: "zh-Hant", now: { time.now },
            phone: built ? ApplePhone(server: serverID, keys: keys, registration: registration) : nil)
        model.pause = { try await pauses.pause($0) }
        await model.load()
        return Rig(
            model: model, server: server, keys: keys, permission: permission,
            registration: registration, pauses: pauses)
    }

    private func sent(_ rig: Rig) -> [String] {
        rig.server.requests.filter { $0.httpMethod != "GET" }.map {
            "\($0.httpMethod ?? "") \($0.url?.lastPathComponent ?? "")"
        }
    }

    func testThePageFollowsTheServerAndThePhone() async {
        let rows: [(String, NoticeAllowed, Bool, NoticePage, Bool)] = [
            (answer(), .unasked, true, .start, false),
            (answer(), .denied, true, .start, false),
            (answer(environment: nil), .allowed, true, .setup, false),
            (answer("on", method: "bark"), .allowed, true, .on, true),
            (answer("failed", method: "bark"), .allowed, true, .bad, true),
            (answer("on", method: "bark", environment: nil), .allowed, true, .on, false),
            (answer("failed", method: "bark", environment: nil), .allowed, true, .bad, false),
            (answer("on"), .allowed, true, .apple, false),
            (answer("on"), .denied, true, .paused, false),
            (answer("on"), .unasked, true, .start, false),
            (answer("failed"), .allowed, true, .start, false),
            (answer("failed"), .denied, true, .start, false),
            (answer("on", environment: nil), .allowed, true, .setup, false),
            (answer("failed", environment: nil), .allowed, true, .setup, false),
            (answer("on"), .allowed, false, .setup, false),
        ]
        for (index, row) in rows.enumerated() {
            let made = await rig(row.0, allowed: row.1, built: row.2)
            XCTAssertEqual(made.model.page, row.3, "row \(index)")
            XCTAssertEqual(made.model.canSwitch, row.4, "row \(index)")
            XCTAssertTrue(made.model.available, "row \(index)")
            XCTAssertEqual(made.permission.asks, 0, "row \(index)")
        }
    }

    func testAnotherAppOrEnvironmentOrNoMethodCannotUseApple() async {
        for wrong in [
            answer(topic: "app.other"), answer(environment: "sandbox"),
            answer(methods: #"["bark"]"#), answer(environment: nil),
        ] {
            let made = await rig(wrong)
            XCTAssertEqual(made.model.page, .setup, wrong)
        }
        let only = await rig(answer(methods: #"["apns"]"#))
        XCTAssertTrue(only.model.available, "no need for Bark")
        let other = await rig(answer(methods: #"["apns"]"#, environment: "sandbox"))
        XCTAssertFalse(other.model.available)
    }

    func testNothingIsShownBeforeThePermissionIsRead() async {
        let server = FakeServer()
        server.reply("GET", "push", 200, answer("on"))
        let permission = FakePermission(.denied)
        permission.hold()
        let registration = PushRegistration(topic: topic) {}
        registration.permission = permission
        let model = NoticeModel(
            client: APIClient(baseURL: Fixtures.base, token: "t", transport: server.transport { _ in }),
            language: "en",
            phone: ApplePhone(server: serverID, keys: MemoryNoticeKeys(), registration: registration))
        let loading = Task { await model.load() }
        await waitFor("the question") { permission.reads == 1 }
        XCTAssertFalse(model.available)
        XCTAssertNil(model.trouble)
        permission.release()
        await loading.value
        XCTAssertEqual(model.page, .paused)
        XCTAssertEqual(model.trouble, .systemOff)
    }

    func testTurningOnSendsATestAndOnlyThenSaves() async throws {
        let made = await rig(answer(), allowed: .unasked)
        await made.model.enable()
        XCTAssertEqual(made.permission.asks, 1)
        XCTAssertEqual(sent(made), ["POST test", "PUT push"])
        let key = try XCTUnwrap(made.keys.key(for: serverID)).bytes.base64EncodedString()
        for request in [made.server.requests("POST", "test")[0], made.server.requests("PUT", "push")[0]] {
            let fields = try body(request)
            XCTAssertEqual(fields["method"] as? String, "apns")
            XCTAssertEqual(fields["token"] as? String, hex)
            XCTAssertEqual(fields["key"] as? String, key)
        }
        XCTAssertEqual(made.model.page, .apple)
        XCTAssertFalse(made.model.enabling)
        XCTAssertTrue(made.model.rowSent)
        XCTAssertNil(made.model.problem)
        made.pauses.end()
        await waitFor("the row") { !made.model.rowSent }
        XCTAssertTrue(made.pauses.durations.contains(.seconds(3)))
    }

    func testARefusalOfTheSystemSendsNothing() async {
        let made = await rig(answer(), allowed: .unasked, asked: .denied)
        await made.model.enable()
        XCTAssertEqual(sent(made), [])
        XCTAssertEqual(made.model.page, .start)
        XCTAssertEqual(made.model.allowed, .denied)
        XCTAssertFalse(made.model.enabling)
        XCTAssertNil(made.model.problem)

        let bark = await rig(answer("on", method: "bark"), allowed: .unasked, asked: .denied)
        XCTAssertFalse(bark.model.switchDenied, "not before the person tries")
        await bark.model.enable()
        XCTAssertEqual(sent(bark), [])
        XCTAssertTrue(bark.model.switchDenied)
        XCTAssertEqual(bark.model.page, .on)
        XCTAssertNil(bark.model.trouble, "Bark goes on working")
        bark.model.leave()
        XCTAssertFalse(bark.model.switchDenied)
    }

    func testATestThatCannotBeSentSavesNothing() async {
        let made = await rig(answer())
        made.server.reply("POST", "test", 502, #"{"error":"push_failed"}"#)
        await made.model.enable()
        XCTAssertEqual(sent(made), ["POST test"])
        XCTAssertEqual(made.model.problem, .testFailed)
        XCTAssertEqual(made.model.page, .start)
        XCTAssertFalse(made.model.enabling)
        made.server.reply("POST", "test", 204)
        await made.model.enable()
        XCTAssertEqual(made.model.page, .apple)
        XCTAssertNil(made.model.problem)
    }

    func testAPhoneWithoutATokenSavesNothing() async {
        let made = await rig(answer())
        let silent = PushRegistration(topic: topic) {}
        silent.permission = made.permission
        silent.pause = { _ in }
        let model = NoticeModel(
            client: APIClient(baseURL: Fixtures.base, token: "t", transport: made.server.transport { _ in }),
            language: "en",
            phone: ApplePhone(server: serverID, keys: made.keys, registration: silent))
        await model.load()
        await model.enable()
        XCTAssertEqual(sent(made), [])
        XCTAssertEqual(model.problem, .testFailed)
    }

    func testTooManyTestsCountDownBeforeTurningOn() async {
        let clock = TestClock()
        let made = await rig(answer(), clock: clock)
        made.server.reply("POST", "test", 429, #"{"error":"rate_limited"}"#, retryAfter: 40)
        await made.model.enable()
        XCTAssertEqual(made.model.secondsLeft, 40)
        XCTAssertNil(made.model.problem)
        XCTAssertFalse(made.model.canEnable)
        XCTAssertFalse(made.model.enabling)
        await made.model.enable()
        XCTAssertEqual(sent(made), ["POST test"])
        clock.advance(40)
        made.model.refresh()
        XCTAssertTrue(made.model.canEnable)
    }

    func testSwitchingFromBarkKeepsTheSwitches() async throws {
        let made = await rig(answer("on", method: "bark"))
        let before = made.model.settings
        await made.model.enable()
        let fields = try body(made.server.requests("PUT", "push").last)
        XCTAssertNil(fields["url"])
        XCTAssertNil(try body(made.server.requests("POST", "test").last)["url"])
        XCTAssertEqual(fields["msg"] as? Bool, false)
        XCTAssertEqual(fields["mention"] as? Bool, true)
        XCTAssertEqual(fields["follow"] as? Bool, true)
        XCTAssertEqual(fields["death"] as? Bool, false)
        XCTAssertEqual(fields["advancement"] as? Bool, true)
        XCTAssertEqual(fields["quest"] as? Bool, false)
        XCTAssertEqual((fields["followed"] as? [[String: Any]])?.compactMap { $0["name"] as? String }, ["Sam"])
        XCTAssertEqual(made.model.page, .apple)
        XCTAssertEqual(made.model.settings, before)
        XCTAssertFalse(made.model.canSwitch)
        XCTAssertEqual(made.model.address, "")
        XCTAssertFalse(made.model.addressMarked)
    }

    func testAFailedSwitchLeavesBarkAsItWas() async {
        let made = await rig(answer("on", method: "bark"))
        made.server.reply("POST", "test", 502, #"{"error":"push_failed"}"#)
        await made.model.enable()
        XCTAssertEqual(sent(made), ["POST test"])
        XCTAssertEqual(made.model.page, .on)
        XCTAssertTrue(made.model.canSwitch)
        XCTAssertTrue(made.model.switchFailed)

        // Another test of the stored address of Bark is a failure of its own.
        await made.model.sendTest()
        XCTAssertEqual(made.model.problem, .testFailed)
        XCTAssertFalse(made.model.switchFailed)
    }

    func testBarkAgainWhereAppleCannotBeUsedKeepsTheSwitches() async throws {
        let made = await rig(answer("on", environment: nil))
        made.keys.set(NoticeKey.make(), for: serverID)
        XCTAssertEqual(made.model.page, .setup)
        made.model.address = typed
        await made.model.sendTest()
        made.server.reply("PUT", "push", 500)
        await made.model.arrived()
        XCTAssertNotNil(made.keys.key(for: serverID), "the server may still send through Apple")
        made.server.reply("PUT", "push", 204)
        await made.model.arrived()
        XCTAssertNil(made.keys.key(for: serverID))
        let fields = try body(made.server.requests("PUT", "push").last)
        XCTAssertEqual(fields["method"] as? String, "bark")
        XCTAssertEqual(fields["url"] as? String, typed)
        XCTAssertEqual(fields["msg"] as? Bool, false)
        XCTAssertEqual(fields["advancement"] as? Bool, true)
        XCTAssertEqual((fields["followed"] as? [Any])?.count, 1)
        XCTAssertEqual(made.model.page, .on)
        XCTAssertNil(made.model.trouble)
    }

    /// Neither the save nor the question after it was answered, and the server has it all the same.
    func testBarkThatWasSavedAfterAllForgetsTheKey() async {
        let made = await rig(answer("on", environment: nil))
        made.keys.set(NoticeKey.make(), for: serverID)
        made.model.address = "https://old.example/KeyOld"
        await made.model.sendTest()
        made.server.reply("PUT", "push", 500)
        made.server.reply("GET", "push", 500)
        await made.model.arrived()
        XCTAssertEqual(made.model.problem, .notSaved)
        XCTAssertNotNil(made.keys.key(for: serverID))
        made.server.reply("GET", "push", 200, answer("on", method: "bark", environment: nil))
        await made.model.load()
        XCTAssertNil(made.keys.key(for: serverID))
        XCTAssertEqual(made.model.page, .on)
        XCTAssertNil(made.model.problem)
    }

    func testASaveThatDidNotArriveSaysSo() async {
        let made = await rig(answer("on", method: "bark"))
        made.server.reply("PUT", "push", 500)
        await made.model.enable()
        XCTAssertEqual(made.model.problem, .notSaved)
        XCTAssertFalse(made.model.switchFailed)
        XCTAssertEqual(made.model.page, .on)
        XCTAssertFalse(made.model.enabling)
        made.server.reply("PUT", "push", 204)
        await made.model.enable()
        XCTAssertEqual(made.model.page, .apple)
        XCTAssertNil(made.model.problem)
    }

    func testASaveThatArrivedThoughItsAnswerDidNot() async {
        let made = await rig(answer())
        made.server.reply("PUT", "push", 500)
        made.server.hold("PUT")
        let enabling = Task { await made.model.enable() }
        await waitFor("the save") { made.server.requests("PUT", "push").count == 1 }
        // The server has it all the same.
        made.server.reply("GET", "push", 200, answeredAfterSaving())
        made.server.release()
        await enabling.value
        XCTAssertNil(made.model.problem)
        XCTAssertEqual(made.model.page, .apple)
    }

    /// With the switches a phone starts with, which is what turning on from off sends.
    private func answeredAfterSaving() -> String {
        #"{"methods":["bark","apns"],"state":"on","method":"apns","tokenHash":"\#(tokenHash)","#
            + #""apns":{"topic":"app.ccysoft.mainfo","environment":"production"},"#
            + #""msg":true,"mention":true,"follow":true,"death":false,"advancement":false,"followed":[]}"#
    }

    func testLeavingThePageBeforeTheSaveTurnsNothingOn() async {
        let made = await rig(answer())
        made.server.hold("POST")
        let enabling = Task { await made.model.enable() }
        await waitFor("the test") { made.server.requests("POST", "test").count == 1 }
        XCTAssertTrue(made.model.enabling)
        made.model.leave()
        XCTAssertFalse(made.model.enabling)
        made.server.release()
        await enabling.value
        XCTAssertEqual(sent(made), ["POST test"])
        XCTAssertEqual(made.model.page, .start)

        let asking = await rig(answer(), allowed: .unasked)
        asking.permission.holdAsk()
        let second = Task { await asking.model.enable() }
        await waitFor("the question of the system") { asking.permission.asks == 1 }
        asking.model.leave()
        asking.permission.release()
        await second.value
        XCTAssertEqual(sent(asking), [])
    }

    func testAServerRemovedWhileTurningOnIsNotSaved() async {
        let made = await rig(answer())
        made.server.hold("POST")
        let enabling = Task { await made.model.enable() }
        await waitFor("the test") { made.server.requests("POST", "test").count == 1 }
        made.model.retire()
        made.server.release()
        await enabling.value
        XCTAssertEqual(sent(made), ["POST test"])
    }

    func testTwoTapsTurnOnOnce() async {
        let made = await rig(answer())
        made.server.hold("POST")
        let first = Task { await made.model.enable() }
        await waitFor("the test") { made.server.requests("POST", "test").count == 1 }
        XCTAssertFalse(made.model.canEnable)
        await made.model.enable()
        made.server.release()
        await first.value
        XCTAssertEqual(sent(made), ["POST test", "PUT push"])
    }

    func testASwitchChangedWhileTurningOnIsKept() async throws {
        let made = await rig(answer("on", method: "bark"))
        made.server.hold("POST")
        let enabling = Task { await made.model.enable() }
        await waitFor("the test") { made.server.requests("POST", "test").count == 1 }
        made.model.toggle(\.death)
        await made.model.saved()
        XCTAssertEqual(try body(made.server.requests("PUT", "push").last)["method"] as? String, "bark")
        made.server.release()
        await enabling.value
        let fields = try body(made.server.requests("PUT", "push").last)
        XCTAssertEqual(fields["method"] as? String, "apns")
        XCTAssertEqual(fields["death"] as? Bool, true)

        // After the switch a change keeps the token the server has.
        made.model.toggle(\.msg)
        await made.model.saved()
        let later = try body(made.server.requests("PUT", "push").last)
        XCTAssertEqual(later["method"] as? String, "apns")
        XCTAssertEqual(later["msg"] as? Bool, true)
        XCTAssertNil(later["token"])
    }

    /// A change that waits behind the save must not be sent as if Bark were still in use.
    func testASwitchChangedDuringTheSaveGoesThroughApple() async throws {
        let made = await rig(answer("on", method: "bark"))
        made.server.hold("PUT")
        let enabling = Task { await made.model.enable() }
        await waitFor("the save") { made.server.requests("PUT", "push").count == 1 }
        made.model.toggle(\.death)
        made.server.release()
        await enabling.value
        await made.model.saved()
        let fields = try body(made.server.requests("PUT", "push").last)
        XCTAssertEqual(fields["method"] as? String, "apns")
        XCTAssertEqual(fields["death"] as? Bool, true)
    }

    func testChangingTheAddressGivesUpTurningOn() async {
        let made = await rig(answer("on", method: "bark"))
        made.server.hold("POST")
        let enabling = Task { await made.model.enable() }
        await waitFor("the test") { made.server.requests("POST", "test").count == 1 }
        made.model.changeAddress()
        XCTAssertFalse(made.model.enabling)
        made.model.address = typed
        made.server.release()
        await enabling.value
        XCTAssertEqual(made.model.page, .edit)
        XCTAssertEqual(made.model.address, typed)
        XCTAssertEqual(sent(made), ["POST test"])
    }

    /// The save waits behind a change of a switch.
    func testLeavingWhileTheSaveWaitsItsTurnTurnsNothingOn() async throws {
        let made = await rig(answer("on", method: "bark"))
        made.server.hold("PUT")
        made.model.toggle(\.death)
        await waitFor("the change") { made.server.requests("PUT", "push").count == 1 }
        let enabling = Task { await made.model.enable() }
        await waitFor("the test") { made.server.requests("POST", "test").count == 1 }
        // Until the answer of the test has put the save in line.
        try await Task.sleep(for: .milliseconds(200))
        made.model.leave()
        made.server.release()
        await enabling.value
        await made.model.saved()
        XCTAssertEqual(sent(made), ["PUT push", "POST test"])
        XCTAssertEqual(made.model.page, .on)
    }

    func testTheAddressOfBarkGoesEvenIfThePageWasLeftDuringTheSave() async {
        let made = await rig(answer("failed", method: "bark"))
        XCTAssertFalse(made.model.address.isEmpty)
        made.server.hold("PUT")
        let enabling = Task { await made.model.enable() }
        await waitFor("the save") { made.server.requests("PUT", "push").count == 1 }
        made.model.leave()
        made.server.release()
        await enabling.value
        XCTAssertEqual(made.model.page, .apple)
        XCTAssertEqual(made.model.address, "")
    }

    func testTurningOffWhileSwitchingStaysOff() async {
        let made = await rig(answer("on", method: "bark"))
        made.server.hold("POST")
        let enabling = Task { await made.model.enable() }
        await waitFor("the test") { made.server.requests("POST", "test").count == 1 }
        await made.model.turnOff()
        made.server.release()
        await enabling.value
        XCTAssertEqual(sent(made), ["POST test", "DELETE push"])
        XCTAssertEqual(made.model.state, .off)
    }

    func testANewTokenWhileTurningOnDoesNotUndoASwitch() async throws {
        let made = await rig(answer("failed", hash: "old"))
        made.keys.set(NoticeKey.make(), for: serverID)
        made.server.hold("POST")
        let enabling = Task { await made.model.enable() }
        await waitFor("the test") { made.server.requests("POST", "test").count == 1 }
        made.model.toggle(\.death)
        await made.model.saved()
        // What the server has from now on, which the new token is sent with.
        made.server.reply(
            "GET", "push", 200,
            answer("failed", hash: "old").replacingOccurrences(
                of: #""death":false"#, with: #""death":true"#))
        await made.model.renew(Data(repeating: 9, count: 32))
        made.server.release()
        await enabling.value
        XCTAssertEqual(try body(made.server.requests("PUT", "push").last)["death"] as? Bool, true)
        XCTAssertTrue(made.model.settings.death)
    }

    func testThroughAppleATestAndAChangeKeepWhatTheServerHas() async throws {
        let made = await rig(answer("on"))
        made.keys.set(NoticeKey.make(), for: serverID)
        await made.model.sendTest()
        let test = try body(made.server.requests("POST", "test").last)
        XCTAssertEqual(test["method"] as? String, "apns")
        XCTAssertNil(test["token"])
        XCTAssertTrue(made.model.rowSent)
        XCTAssertEqual(made.model.page, .apple)
        made.model.toggle(\.msg)
        await made.model.saved()
        let change = try body(made.server.requests("PUT", "push").last)
        XCTAssertEqual(change["method"] as? String, "apns")
        XCTAssertNil(change["token"])
        await made.model.turnOff()
        XCTAssertNil(made.keys.key(for: serverID))
        XCTAssertEqual(made.model.page, .start)
    }

    func testTheAppGoesOnAfterTheSettingsOfThePhoneAllowIt() async {
        let made = await rig(answer(), allowed: .denied)
        made.permission.set(.allowed)
        await made.model.becameActive()
        XCTAssertEqual(sent(made), [], "not without the button")

        let still = await rig(answer(), allowed: .denied)
        still.model.openedSettings()
        await still.model.becameActive()
        XCTAssertEqual(sent(still), [])
        still.permission.set(.allowed)
        await still.model.becameActive()
        XCTAssertEqual(sent(still), [], "only at the first return")

        let left = await rig(answer(), allowed: .denied)
        left.model.openedSettings()
        left.model.leave()
        left.permission.set(.allowed)
        await left.model.becameActive()
        XCTAssertEqual(sent(left), [])

        for state in [answer(), answer("failed"), answer("on", method: "bark")] {
            let go = await rig(state, allowed: .denied)
            if go.model.canSwitch { await go.model.enable() }
            go.model.openedSettings()
            go.permission.set(.allowed)
            await go.model.becameActive()
            XCTAssertEqual(sent(go), ["POST test", "PUT push"], state)
            XCTAssertEqual(go.model.page, .apple, state)
        }

        let paused = await rig(answer("on"), allowed: .denied)
        paused.model.openedSettings()
        paused.permission.set(.allowed)
        await paused.model.becameActive()
        XCTAssertEqual(paused.model.page, .apple)
        XCTAssertEqual(sent(paused), [], "it was on all along")
    }

    func testTheDotSaysWhatIsWrong() async {
        let rows: [(String, NoticeAllowed, NoticeTrouble?)] = [
            (answer(), .denied, nil),
            (answer("on", method: "bark"), .denied, nil),
            (answer("failed", method: "bark"), .allowed, .bark),
            (answer("on"), .allowed, nil),
            (answer("on"), .denied, .systemOff),
            (answer("on"), .unasked, .other),
            (answer("failed"), .denied, .systemOff),
            (answer("failed"), .allowed, .other),
        ]
        for (index, row) in rows.enumerated() {
            let made = await rig(row.0, allowed: row.1)
            XCTAssertEqual(made.model.trouble, row.2, "row \(index)")
        }
    }

    func testKeysAndTokensAreNotPrinted() async throws {
        let made = await rig(answer())
        await made.model.enable()
        let key = try XCTUnwrap(made.keys.key(for: serverID)).bytes.base64EncodedString()
        var printed = String(describing: made.model) + String(reflecting: made.model)
        dump(made.model, to: &printed)
        XCTAssertFalse(printed.contains(hex))
        XCTAssertFalse(printed.contains(key))
    }
}

/// The permission of the system, set by the test.
final class FakePermission: NoticePermission, @unchecked Sendable {
    private let lock = NSLock()
    private var current: NoticeAllowed
    private let answer: NoticeAllowed
    private var holdsState = false
    private var holdsAsk = false
    private var asked = 0
    private var read = 0

    init(_ current: NoticeAllowed, answer: NoticeAllowed = .allowed) {
        self.current = current
        self.answer = answer
    }

    var asks: Int { lock.withLock { asked } }
    var reads: Int { lock.withLock { read } }
    func set(_ new: NoticeAllowed) { lock.withLock { current = new } }
    func hold() { lock.withLock { holdsState = true } }
    func holdAsk() { lock.withLock { holdsAsk = true } }
    func release() {
        lock.withLock {
            holdsState = false
            holdsAsk = false
        }
    }

    func state() async -> NoticeAllowed {
        lock.withLock { read += 1 }
        while lock.withLock({ holdsState }) { try? await Task.sleep(for: .milliseconds(5)) }
        return lock.withLock { current }
    }

    func ask() async {
        lock.withLock { asked += 1 }
        while lock.withLock({ holdsAsk }) { try? await Task.sleep(for: .milliseconds(5)) }
        lock.withLock { current = answer }
    }
}

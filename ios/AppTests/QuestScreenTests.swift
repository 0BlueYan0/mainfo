import SwiftUI
import WaypostKit
import XCTest

@testable import Waypost

/// The pages of the quests on the smallest phone, drawn into the screenshots of a test run. On the
/// usual phone the UI tests go through all of them.
@MainActor
final class QuestScreenTests: XCTestCase {
    private let size = CGSize(width: 375, height: 667)

    private struct Host: View {
        let timeline: TimelineModel
        let quests: QuestModel
        @State var nav: QuestNav
        /// Drawn alone, as the picture of a window has no sheets.
        let sheet: QuestNav.Sheet?

        var body: some View {
            Group {
                switch sheet {
                case .chapters: QuestChapters(model: quests, nav: $nav)
                case .quest: QuestSheet(model: quests, camera: QuestMapCamera(), nav: $nav)
                case nil: QuestScreen(timeline: timeline, quests: quests, nav: $nav, openMenu: {})
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func shoot(_ host: Host, _ name: String, large: Bool) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = UIHostingController(
            rootView: host.fontDesign(.rounded).schemePalette()
                .environment(\.dynamicTypeSize, large ? .accessibility1 : .large))
        window.isHidden = false
        // The pictures arrive and the map draws itself in the next frames.
        try await Task.sleep(for: .seconds(1))
        await host.quests.settled()
        try await Task.sleep(for: .milliseconds(300))
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
        }
        window.isHidden = true
        let picture = XCTAttachment(image: image)
        picture.name = "shot-q-se-\(name)-\(large ? "large" : "light")"
        picture.lifetime = .keepAlways
        add(picture)
    }

    func testTheQuestsOnTheSmallestPhone() async throws {
        let store = ServerStore(directory: temporaryFolder(), tokens: MemoryTokenStore()) { report in
            FakeServer().transport(report)
        }
        store.setActive(true)
        store.enterDemo(language: "zh-Hant")
        defer { store.leaveDemo() }
        let timeline = try XCTUnwrap(store.model)
        let quests = try XCTUnwrap(store.quests)
        await quests.refresh()
        await quests.openChapter("D2")
        XCTAssertEqual(quests.page, .ready)

        for large in [false, true] {
            func host(_ nav: QuestNav, _ sheet: QuestNav.Sheet? = nil) -> Host {
                Host(timeline: timeline, quests: quests, nav: nav, sheet: sheet)
            }
            try await shoot(host(QuestNav()), "home", large: large)
            var map = QuestNav()
            map.locate("D25", in: "D2")
            try await shoot(host(map), "map", large: large)
            try await shoot(host(map, .chapters), "list", large: large)
            var reading = QuestNav()
            reading.read("D25")
            try await shoot(host(reading, .quest), "locked", large: large)
            reading.read("D22")
            try await shoot(host(reading, .quest), "half", large: large)
        }
    }
}

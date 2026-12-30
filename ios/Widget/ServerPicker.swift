import AppIntents
import Foundation

// Only in the widget. The system may ask any target that has these, and the app would answer in
// another process.

/// What holding a widget and choosing "Edit Widget" offers.
struct ChooseServer: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Server"

    @Parameter(title: "Server") var server: ServerChoice?

    /// Without an answer it is as if nothing had been chosen.
    var choice: WidgetChoice { server.flatMap { UUID(uuidString: $0.id) }.map(WidgetChoice.server) ?? .app }
}

/// One of the servers, or whichever the app shows.
struct ServerChoice: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Server"
    static let defaultQuery = ServerChoices()
    static let app = ServerChoice(id: "app", name: "")

    let id: String
    let name: String

    var displayRepresentation: DisplayRepresentation {
        // A name is put into the words and not looked up as one.
        id == Self.app.id
            ? DisplayRepresentation(title: "Same as the app") : DisplayRepresentation(title: "\(name)")
    }
}

struct ServerChoices: EntityQuery {
    func suggestedEntities() async throws -> [ServerChoice] {
        let servers = try KeychainSharedServers().read()?.servers ?? []
        return [.app] + servers.map { ServerChoice(id: $0.id.uuidString, name: $0.name) }
    }

    /// Without those that are gone.
    func entities(for ids: [String]) async throws -> [ServerChoice] {
        guard let all = try? await suggestedEntities() else {
            // As before the first unlock after a restart. What was chosen must not be lost for that.
            return ids.map { ServerChoice(id: $0, name: "") }
        }
        return ids.compactMap { id in all.first { $0.id == id } }
    }

    func defaultResult() async -> ServerChoice? { .app }
}

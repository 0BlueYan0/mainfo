import Foundation
import MainfoKit

/// The last answer about playtime of one server, kept to show it without the server. It is small
/// enough to be read when its model is made.
struct RankStore {
    let file: URL

    /// Beside the timeline of the server.
    init(directory: URL, server: UUID) {
        file = directory.appending(path: "playtime-\(server.uuidString.lowercased()).json")
    }

    /// `nil` also for a file that cannot be read.
    func read() -> PlayTimes? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(PlayTimes.self, from: $0) }
    }

    var written: Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    func write(_ times: PlayTimes) {
        guard let data = try? JSONEncoder().encode(times) else { return }
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func delete() {
        try? FileManager.default.removeItem(at: file)
    }
}

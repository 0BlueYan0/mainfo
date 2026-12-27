import Foundation
import Synchronization
import WaypostKit

/// An answer as it is kept: what it says, the `ETag` it can be asked for again with, and for the
/// book and the chapters the `book` tag of the state it was last confirmed under.
struct KeptQuests<Value: Sendable>: Sendable {
    let value: Value
    let etag: String?
    let tag: String
}

/// The quests of one server as kept on the phone. Every file is written whole and holds all that
/// belongs together, so that a write cut off cannot pair new data with an old `ETag`.
///
/// Reading, decoding and writing happen here, away from the screen.
actor QuestStore {
    private struct Envelope: Codable {
        var language: String
        var tag: String
        var etag: String?
        var data: Data
    }

    private let folder: URL
    /// Behind a lock and not in the actor, so that closing waits for a write under way and nothing
    /// is written after it returns: the folder may be deleted right then.
    private let closed = Mutex(false)

    init(folder: URL) {
        self.folder = folder
    }

    nonisolated func close() {
        closed.withLock { $0 = true }
    }

    // MARK: The answers

    func book(language: String) -> KeptQuests<QuestBook>? {
        read(QuestBook.self, "book", language)
    }

    func state(language: String) -> KeptQuests<QuestProgress>? {
        read(QuestProgress.self, "state", language)
    }

    func chapter(_ id: String, language: String) -> KeptQuests<QuestDetails>? {
        guard let name = Self.chapterFile(id),
            let kept = read(QuestDetails.self, name, language), kept.value.id == id
        else { return nil }
        return kept
    }

    func keepBook(_ data: Data, etag: String?, tag: String, language: String) {
        write("book", Envelope(language: language, tag: tag, etag: etag, data: data))
    }

    func keepState(_ data: Data, etag: String?, language: String) {
        write("state", Envelope(language: language, tag: "", etag: etag, data: data))
    }

    func keepChapter(_ id: String, _ data: Data, etag: String?, tag: String, language: String) {
        guard let name = Self.chapterFile(id) else { return }
        write(name, Envelope(language: language, tag: tag, etag: etag, data: data))
    }

    /// The server still says the same. The date of the file is when it last did.
    func confirmState() {
        let file = folder.appending(path: "state")
        closed.withLock { closed in
            guard !closed else { return }
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        }
    }

    func stateDate() -> Date? {
        let file = folder.appending(path: "state")
        return (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    /// The server still has the book of this `etag`, now under another tag.
    func confirmBook(tag: String, etag: String?, language: String) {
        retag("book", tag, etag: etag, language: language)
    }

    func confirmChapter(_ id: String, tag: String, etag: String?, language: String) {
        if let name = Self.chapterFile(id) { retag(name, tag, etag: etag, language: language) }
    }

    func dropChapter(_ id: String) {
        if let name = Self.chapterFile(id) { remove(folder.appending(path: name)) }
    }

    /// For a server without quests. The pictures stay, as a name always stands for the same one.
    func forget() {
        for name in names(in: folder) where name != "icons" {
            remove(folder.appending(path: name))
        }
    }

    // MARK: Pictures

    func pictures(_ wanted: [String]) -> [String: QuestImage] {
        var found: [String: QuestImage] = [:]
        for name in wanted {
            let file = pictureFile(name)
            guard let data = try? Data(contentsOf: file) else { continue }
            if let picture = QuestImage.decode(data) {
                found[name] = picture
            } else {
                remove(file)
            }
        }
        return found
    }

    /// `nil`, and nothing kept, when it is not a picture.
    func keepPicture(_ data: Data, _ name: String) -> QuestImage? {
        guard let picture = QuestImage.decode(data) else { return nil }
        // A picture that cannot be written is still shown.
        write(data, to: pictureFile(name))
        return picture
    }

    /// Drops the chapters the book no longer has, then the pictures that neither the book nor a
    /// kept chapter uses.
    func prune(_ book: QuestBook) {
        let chapters = Set(book.chapters.compactMap { Self.chapterFile($0.id) })
        var used = Set(book.chapters.flatMap { $0.quests.compactMap(\.icon) })
        for name in names(in: folder) where name.hasPrefix("chapter-") {
            let file = folder.appending(path: name)
            guard chapters.contains(name), let envelope = envelope(file),
                let details = try? JSONDecoder().decode(QuestDetails.self, from: envelope.data)
            else {
                remove(file)
                continue
            }
            used.formUnion(details.icons)
        }
        let kept = Set(used.map { pictureFile($0).lastPathComponent })
        let icons = folder.appending(path: "icons")
        for name in names(in: icons) where !kept.contains(name) {
            remove(icons.appending(path: name))
        }
    }

    // MARK: Files

    /// Names of files are made from ids and names of the server, which are spelled out in lowercase
    /// hex: that holds no path, and two that differ only in case stay two files.
    private static func spelled(_ text: String) -> String {
        text.utf8.map { String(format: "%02x", $0) }.joined()
    }

    private static func chapterFile(_ id: String) -> String? {
        QuestModel.isName(id) ? "chapter-" + spelled(id) : nil
    }

    private func pictureFile(_ name: String) -> URL {
        folder.appending(path: "icons").appending(path: Self.spelled(name))
    }

    private func names(in folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    private func envelope(_ file: URL) -> Envelope? {
        (try? Data(contentsOf: file))
            .flatMap { try? PropertyListDecoder().decode(Envelope.self, from: $0) }
    }

    private func read<Value: Decodable & Sendable>(
        _ type: Value.Type, _ name: String, _ language: String
    ) -> KeptQuests<Value>? {
        guard let envelope = envelope(folder.appending(path: name)), envelope.language == language,
            let value = try? JSONDecoder().decode(type, from: envelope.data)
        else { return nil }
        return KeptQuests(value: value, etag: envelope.etag, tag: envelope.tag)
    }

    /// Only the file that holds what was confirmed. An earlier write may have failed and left an
    /// older answer, which under the new tag would never be asked for again.
    private func retag(_ name: String, _ tag: String, etag: String?, language: String) {
        guard let etag, var envelope = envelope(folder.appending(path: name)),
            envelope.etag == etag, envelope.language == language
        else { return }
        envelope.tag = tag
        write(name, envelope)
    }

    private func write(_ name: String, _ envelope: Envelope) {
        let encoder = PropertyListEncoder()
        // Keeps the data as it is, without spelling it out in text.
        encoder.outputFormat = .binary
        guard let data = try? encoder.encode(envelope) else { return }
        write(data, to: folder.appending(path: name))
    }

    private func write(_ data: Data, to file: URL) {
        closed.withLock { closed in
            guard !closed else { return }
            try? FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    private func remove(_ file: URL) {
        closed.withLock { closed in
            guard !closed else { return }
            try? FileManager.default.removeItem(at: file)
        }
    }
}

extension QuestDetails {
    /// The names of the pictures of the tasks and rewards.
    var icons: [String] {
        quests.flatMap { $0.tasks.compactMap(\.icon) + $0.rewards.compactMap(\.icon) }
    }
}

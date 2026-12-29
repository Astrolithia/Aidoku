import Foundation

extension ShioriServerLibrary {
    nonisolated struct Summary: Decodable, Equatable, Sendable {
        let series: Int
        let books: Int
        let changes: Int64
        let novels: Int?
        let token_scope: String?

        init(series: Int, books: Int, changes: Int64, novels: Int? = nil, token_scope: String? = nil) {
            self.series = series
            self.books = books
            self.changes = changes
            self.novels = novels
            self.token_scope = token_scope
        }

        var isReadOnlyToken: Bool { token_scope == "read" }
        var isWriteToken: Bool { token_scope == "write" }
    }

    nonisolated struct Updates: Sendable {
        struct Item: Identifiable, Sendable {
            enum Kind: Equatable, Sendable {
                case series
                case book(pages: Int, version: Int)
            }
            let id: Int64
            let title: String
            let kind: Kind
            let directory: URL
        }
        let after: Int64
        let next: Int64
        let hasMore: Bool
        let items: [Item]
    }

    private nonisolated struct Batch: Decodable {
        struct Event: Decodable {
            struct Payload: Decodable {
                let id: String
                let series_id: String?
                let title: String
                let pages: Int?
                let asset_version: Int?
            }
            let cursor: Int64
            let entity_type: String
            let entity_id: String
            let action: String
            let payload: Payload
        }
        let items: [Event]
        let next_cursor: Int64
        let has_more: Bool
    }

    var summaryURL: URL { base.appendingPathComponent("api/v1/library") }

    func changesURL(after cursor: Int64) throws -> URL {
        guard cursor >= 0 else { throw InvalidPage() }
        return base.appendingPathComponent("api/v1/changes").appending(queryItems: [
            URLQueryItem(name: "after", value: String(cursor)), URLQueryItem(name: "limit", value: "50")
        ])
    }

    func summary(_ data: Data) throws -> Summary {
        guard let value = try? JSONDecoder().decode(Summary.self, from: data),
              value.series >= 0, value.books >= 0, value.changes >= 0 else { throw InvalidPage() }
        return value
    }

    func updates(_ data: Data, after: Int64) throws -> Updates {
        guard after >= 0, data.count <= OPDSCatalogue.maxFeedBytes,
              let page = try? JSONDecoder().decode(Batch.self, from: data), page.items.count <= 50,
              !page.has_more || !page.items.isEmpty else { throw InvalidPage() }
        var cursor = after
        var items = [Updates.Item]()
        for event in page.items {
            let payload = event.payload
            guard event.cursor > cursor, event.action == "upsert", event.entity_id == payload.id,
                  validID(payload.id), !payload.title.isEmpty else { throw InvalidPage() }
            let series: String
            let kind: Updates.Item.Kind
            switch event.entity_type {
            case "series":
                series = payload.id
                kind = .series
            case "book":
                guard let id = payload.series_id, validID(id), let pages = payload.pages, pages >= 0,
                      let version = payload.asset_version, version > 0 else { throw InvalidPage() }
                series = id
                kind = .book(pages: pages, version: version)
            default:
                throw InvalidPage()
            }
            cursor = event.cursor
            items.append(.init(id: cursor, title: payload.title, kind: kind,
                               directory: root.appendingPathComponent("\(series)/books")))
        }
        guard page.next_cursor == cursor else { throw InvalidPage() }
        return Updates(after: after, next: cursor, hasMore: page.has_more, items: items)
    }
}

/// Local acknowledgement only. Do not persist server URLs, searches, book metadata or credentials.
@MainActor
struct ShioriUpdateBookmark {
    let key: String
    let defaults: UserDefaults

    init?(library: ShioriServerLibrary, defaults: UserDefaults = .standard) {
        guard let scope = OPDSLocalIdentity.directoryKey(url: library.root, account: "", authentication: .bearer) else { return nil }
        key = "ShioriServer.acknowledgedChanges.v1." + scope
        self.defaults = defaults
    }

    var cursor: Int64 {
        max(0, (defaults.object(forKey: key) as? NSNumber)?.int64Value ?? 0)
    }

    @discardableResult
    func acknowledge(_ updates: ShioriServerLibrary.Updates) -> Bool {
        guard updates.after == cursor, updates.next > updates.after else { return false }
        defaults.set(updates.next, forKey: key)
        return true
    }

    func reset(from previous: Int64, to summary: ShioriServerLibrary.Summary) {
        if cursor == previous { defaults.set(summary.changes, forKey: key) }
    }
}

import AidokuMacRunner

struct CommunityBrowseFilter: Identifiable {
    struct Option {
        let title: String
        let value: String
    }

    enum Kind {
        case select(options: [Option], defaultID: String)
        case sort(options: [String], canAscend: Bool, defaultIndex: Int, defaultAscending: Bool)
    }

    let id: String
    let title: String
    let kind: Kind

    init?(_ filter: AidokuMacRunner.Filter) {
        guard filter.hideFromHeader != true else { return nil }
        id = filter.id
        title = filter.title ?? filter.id
        switch filter.value {
        case .select(let value):
            guard let first = value.options.first else { return nil }
            let ids = value.ids ?? []
            let options = value.options.enumerated().map { index, option in
                Option(title: option, value: ids.indices.contains(index) ? ids[index] : option)
            }
            kind = .select(options: options, defaultID: value.defaultValue ?? ids.first ?? first)
        case .sort(let canAscend, let options, let defaultValue):
            guard !options.isEmpty else { return nil }
            let index = defaultValue?.index ?? 0
            kind = .sort(
                options: options,
                canAscend: canAscend,
                defaultIndex: options.indices.contains(index) ? index : 0,
                defaultAscending: defaultValue?.ascending ?? false
            )
        default:
            return nil
        }
    }
}

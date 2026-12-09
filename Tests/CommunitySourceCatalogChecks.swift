import Foundation

@main
struct CommunitySourceCatalogChecks {
    static func main() throws {
        let data = Data("""
        {"name":"Aidoku Community Sources","sources":[
          {"id":"zh.example","name":"示例","version":4,"downloadURL":"sources/zh.example.aix",
           "iconURL":"icons/zh.example-v4.png","languages":["zh"]},
          {"id":"en.old","name":"Older Entry","version":1,"downloadURL":"sources/en.old.aix"},
          {"id":"zh.foreign","name":"外部图标","version":2,"downloadURL":"sources/zh.foreign.aix",
           "iconURL":"https://other.example/icon.png","languages":[]},
          {"id":"zh.insecure","name":"不安全协议","version":1,"downloadURL":"sources/zh.insecure.aix",
           "iconURL":"http://aidoku-community.github.io/sources/icons/example.png"}
        ]}
        """.utf8)
        let catalog = try JSONDecoder().decode(CommunitySourceCatalog.self, from: data)
        let index = URL(string: "https://aidoku-community.github.io/sources/index.min.json")!
        let current = catalog.sources[0]
        try expect(current.languages == ["zh"] && current.version == 4, "decode visible language and version metadata")
        try expect(current.iconAddress(relativeTo: index)?.absoluteString
                   == "https://aidoku-community.github.io/sources/icons/zh.example-v4.png",
                   "resolve relative icon paths against the catalog location")
        try expect(catalog.sources[1].iconAddress(relativeTo: index) == nil && catalog.sources[1].languages == nil,
                   "older catalog entries without an icon or language still load and remain installable")
        try expect(catalog.sources.dropFirst(2).allSatisfy { $0.iconAddress(relativeTo: index) == nil },
                   "reject remote icons outside the catalog's HTTPS host without dropping their rows")
        print("Community source catalog checks passed")
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error {
        let reason: String
    }
}

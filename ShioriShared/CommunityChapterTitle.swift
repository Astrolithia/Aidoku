import Foundation
#if canImport(AidokuMacRunner)
import AidokuMacRunner
#endif

nonisolated enum CommunityChapterTitle {
    static func display(name: String?, chapterNumber: Float?, volumeNumber: Float?) -> String {
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let prefix: String
        if let chapterNumber, chapterNumber.isFinite {
            prefix = "第 \(chapterNumber.formatted()) 话"
        } else if let volumeNumber, volumeNumber.isFinite {
            prefix = "第 \(volumeNumber.formatted()) 卷"
        } else {
            return name.isEmpty ? "未命名章节" : name
        }
        return name.isEmpty ? prefix : "\(prefix) · \(name)"
    }
}

#if canImport(AidokuMacRunner)
extension AidokuMacRunner.Chapter {
    var communityDisplayTitle: String {
        CommunityChapterTitle.display(name: title, chapterNumber: chapterNumber, volumeNumber: volumeNumber)
    }
}
#endif

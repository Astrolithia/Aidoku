import SwiftUI

/// One preference for all volume details; shelf and catalogue roots do not use it.
enum ComicVolumeLayout: String {
    case cards, list

    static let storageKey = "library.comicVolumeLayout"
}

struct ComicVolumeLayoutPicker: View {
    @Binding var layout: ComicVolumeLayout

    var body: some View {
        Picker("卷册显示方式", selection: $layout) {
            Text("卡片").tag(ComicVolumeLayout.cards)
            Text("列表").tag(ComicVolumeLayout.list)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 100)
        .help("切换所有作品详情的卷册布局")
    }
}

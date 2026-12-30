import SwiftUI

struct ShioriIngestNamingEditor: View {
    let initialFormat: ShioriIngestNaming.Format
    let sampleSeries: String
    let sampleVolume: String
    let sampleRawVolume: String
    let sampleFilename: String
    let sampleMediaFormat: ShioriIngest.MediaFormat
    let onSave: (ShioriIngestNaming.Format) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var titleTemplate: String
    @State private var pathTemplate: String

    init(
        initialFormat: ShioriIngestNaming.Format,
        sampleSeries: String = "幼女战记",
        sampleVolume: String = "1",
        sampleRawVolume: String = "卷一",
        sampleFilename: String = "【Kmoe】幼女战记[卷一].cbz",
        sampleMediaFormat: ShioriIngest.MediaFormat = .cbz,
        onSave: @escaping (ShioriIngestNaming.Format) -> Void
    ) {
        self.initialFormat = initialFormat
        self.sampleSeries = sampleSeries.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "幼女战记" : sampleSeries
        self.sampleVolume = ShioriIngestNaming.parseVolumeInput(sampleVolume) != nil ? sampleVolume : "1"
        self.sampleRawVolume = sampleRawVolume.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "卷一" : sampleRawVolume
        self.sampleFilename = sampleFilename.isEmpty ? "【Kmoe】幼女战记[卷一].cbz" : sampleFilename
        self.sampleMediaFormat = sampleMediaFormat
        self.onSave = onSave
        _titleTemplate = State(initialValue: initialFormat.titleTemplate)
        _pathTemplate = State(initialValue: initialFormat.pathTemplate)
    }

    private var draftFormat: ShioriIngestNaming.Format {
        ShioriIngestNaming.Format(
            titleTemplate: titleTemplate.trimmingCharacters(in: .whitespacesAndNewlines),
            pathTemplate: pathTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private var canSave: Bool {
        !draftFormat.titleTemplate.isEmpty && !draftFormat.pathTemplate.isEmpty
    }

    private var previewTitle: String {
        ShioriIngestNaming.renderTitle(
            format: canSave ? draftFormat : .default,
            seriesTitle: sampleSeries,
            volume: sampleVolume,
            rawVolumeLabel: sampleRawVolume,
            originalFilename: sampleFilename,
            mediaFormat: sampleMediaFormat
        )
    }

    private var previewPath: String {
        ShioriIngestNaming.renderRelativePath(
            format: canSave ? draftFormat : .default,
            seriesTitle: sampleSeries,
            volume: sampleVolume,
            rawVolumeLabel: sampleRawVolume,
            title: previewTitle,
            originalFilename: sampleFilename,
            mediaFormat: sampleMediaFormat
        )
    }

    private static let placeholderHints: [(token: String, label: String)] = [
        ("{series}", "系列名"),
        ("{vol_raw}", "原卷/话标"),
        ("{unit}", "卷/话单位"),
        ("{vol02}", "两位编号 01"),
        ("{vol_cn}", "中文编号 一"),
        ("{vol}", "数字编号 1"),
        ("{title}", "单卷标题"),
        ("{ext}", "扩展名")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("入库命名格式").font(.title2.bold())
            Text("自动从文件名提取系列名与卷号后，按下方模板生成单卷标题与目录相对路径。无卷号文件会保持原文件名，不会编造卷号。")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(ShioriIngestNaming.Preset.allCases) { preset in
                        let selected = draftFormat == preset.format
                        if selected {
                            Button(preset.label) {
                                titleTemplate = preset.format.titleTemplate
                                pathTemplate = preset.format.pathTemplate
                            }
                            .buttonStyle(.glassProminent)
                            .font(.callout)
                            .frame(height: 32)
                        } else {
                            Button(preset.label) {
                                titleTemplate = preset.format.titleTemplate
                                pathTemplate = preset.format.pathTemplate
                            }
                            .buttonStyle(.glass)
                            .font(.callout)
                            .frame(height: 32)
                        }
                    }
                }
            }

            Grid(alignment: .leading, verticalSpacing: 12) {
                GridRow {
                    Text("单卷标题模板")
                    TextField("{series} - {vol_raw}", text: $titleTemplate)
                        .font(.system(.callout, design: .monospaced))
                }
                GridRow {
                    Text("相对路径模板")
                    TextField("{series}/{series} - {vol_raw}.{ext}", text: $pathTemplate)
                        .font(.system(.callout, design: .monospaced))
                }
            }
            .textFieldStyle(.roundedBorder)

            VStack(alignment: .leading, spacing: 6) {
                Text("可用占位符")
                    .foregroundStyle(.secondary)
                Text(Self.placeholderHints.map { "\($0.token) \($0.label)" }.joined(separator: "  ·  "))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("实时预览")
                    .font(.callout.weight(.semibold))
                Grid(alignment: .leading, verticalSpacing: 6) {
                    GridRow {
                        Text("系列名称").foregroundStyle(.secondary)
                        Text(sampleSeries)
                    }
                    GridRow {
                        Text("单卷标题").foregroundStyle(.secondary)
                        Text(previewTitle).font(.system(.callout, design: .monospaced))
                    }
                    GridRow {
                        Text("目标路径").foregroundStyle(.secondary)
                        Text(previewPath).font(.system(.callout, design: .monospaced))
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14))

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button("恢复默认") {
                        titleTemplate = ShioriIngestNaming.Format.default.titleTemplate
                        pathTemplate = ShioriIngestNaming.Format.default.pathTemplate
                    }
                    .buttonStyle(.glass)
                    .font(.callout)
                    .frame(height: 32)
                    Spacer()
                    Button("取消") { dismiss() }
                        .buttonStyle(.glass)
                        .font(.callout)
                        .frame(height: 32)
                        .keyboardShortcut(.cancelAction)
                    Button("保存并应用") {
                        let clean = draftFormat
                        clean.save()
                        onSave(clean)
                        dismiss()
                    }
                    .buttonStyle(.glassProminent)
                    .font(.callout)
                    .frame(height: 32)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
                }
            }
        }
        .font(.callout)
        .padding(24)
        .frame(width: 560)
    }
}

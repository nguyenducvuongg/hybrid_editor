import Foundation

/// Curated starter LUTs, Templates, and Effects indexed automatically into `AssetRegistry`.
enum BuiltInAssetSeeds: Sendable {
    static let short9x16Template = TemplateDescriptor(
        id: "builtin:tpl-short-9x16",
        name: "Short 9:16 Bán Hàng Nhanh",
        category: .projectBlueprint,
        aspectRatio: "9:16",
        frameRate: 60.0,
        defaultDurationSec: 22.0,
        defaultStyleId: nil,
        slots: [
            TemplateSlot(
                id: "slot_hook",
                label: "Cảnh mở đầu 2 giây",
                kind: .video,
                trackIndex: 0,
                startTimeSec: 0,
                minDurationSec: 1.5,
                maxDurationSec: 3.0,
                fitPolicy: .trimToSlot
            ),
            TemplateSlot(
                id: "slot_aroll",
                label: "Đoạn A-Roll chính",
                kind: .video,
                trackIndex: 0,
                startTimeSec: 2.0,
                minDurationSec: 4.0,
                maxDurationSec: nil,
                fitPolicy: .stretchSlotToMedia
            ),
            TemplateSlot(
                id: "slot_bgm",
                label: "Nhạc nền sôi động",
                kind: .audio,
                trackIndex: 100,
                startTimeSec: 0,
                minDurationSec: 10.0,
                maxDurationSec: nil,
                fitPolicy: .loopMedia
            ),
            TemplateSlot(
                id: "slot_cta",
                label: "Thẻ kêu gọi hành động",
                kind: .text,
                trackIndex: 1,
                startTimeSec: 18.0,
                minDurationSec: 2.0,
                maxDurationSec: 4.0,
                fitPolicy: .trimToSlot,
                defaultText: "Đặt hàng ngay hôm nay",
                maxCharacters: 42
            ),
        ],
        fixedTrackItems: [],
        requiredAssetIds: ["builtin:lut-warm-film", "builtin:elem-karaoke-vn"]
    )

    static let talkingHead16x9Template = TemplateDescriptor(
        id: "builtin:tpl-talking-head-16x9",
        name: "Talking-Head 16:9 Kiến Thức",
        category: .projectBlueprint,
        aspectRatio: "16:9",
        frameRate: 30.0,
        defaultDurationSec: 45.0,
        defaultStyleId: nil,
        slots: [
            TemplateSlot(
                id: "slot_intro",
                label: "Giới thiệu chủ đề",
                kind: .video,
                trackIndex: 0,
                startTimeSec: 0,
                minDurationSec: 3.0,
                maxDurationSec: 8.0,
                fitPolicy: .autoReframeFace
            ),
            TemplateSlot(
                id: "slot_body",
                label: "Nội dung chia sẻ A-Roll",
                kind: .video,
                trackIndex: 0,
                startTimeSec: 5.0,
                minDurationSec: 10.0,
                maxDurationSec: nil,
                fitPolicy: .stretchSlotToMedia
            ),
            TemplateSlot(
                id: "slot_title",
                label: "Tiêu đề nổi bật",
                kind: .text,
                trackIndex: 1,
                startTimeSec: 0.5,
                minDurationSec: 2.5,
                maxDurationSec: 4.0,
                fitPolicy: .trimToSlot,
                defaultText: "3 Mẹo Tối Ưu Quy Trình",
                maxCharacters: 48
            ),
        ],
        fixedTrackItems: [],
        requiredAssetIds: ["builtin:lut-rec709-clean"]
    )

    static let templates: [String: TemplateDescriptor] = [
        short9x16Template.id: short9x16Template,
        talkingHead16x9Template.id: talkingHead16x9Template,
    ]

    static let manifest = AssetManifest(
        id: "builtin",
        name: "Hybrid Editor Core Resources",
        version: "2.1.0",
        minAppVersion: "2.1.0",
        author: "Hybrid Editor",
        license: "MIT",
        summary: "Built-in starter LUTs, templates, transitions, and Vietnamese creator elements",
        origin: .builtIn,
        entries: [
            AssetEntry(
                id: "builtin:lut-rec709-clean",
                kind: .lut,
                name: "Rec.709 Sạch Tự Nhiên",
                summary: "Màu chuẩn trung tính giữ chi tiết da người nói",
                tags: ["lut", "màu", "rec709", "sạch", "tự nhiên", "talking-head"],
                relativePath: "builtin/luts/rec709_clean.cube",
                sha256: "builtin",
                fileSizeBytes: 0,
                metadata: AssetTechnicalMetadata(defaultParameters: ["intensity": 0.85])
            ),
            AssetEntry(
                id: "builtin:lut-warm-film",
                kind: .lut,
                name: "Phim Ấm Điện Ảnh",
                summary: "Tông vàng ấm nổi khối cho review sản phẩm và vlog",
                tags: ["lut", "màu", "ấm", "điện ảnh", "film", "warm", "vlog"],
                relativePath: "builtin/luts/warm_film.cube",
                sha256: "builtin",
                fileSizeBytes: 0,
                metadata: AssetTechnicalMetadata(defaultParameters: ["intensity": 0.80])
            ),
            AssetEntry(
                id: "builtin:lut-cool-cinema",
                kind: .lut,
                name: "Điện Ảnh Lạnh Tối Giản",
                summary: "Tương phản sâu sắc nét cho công nghệ và đường phố",
                tags: ["lut", "màu", "lạnh", "điện ảnh", "cool", "cinema", "đường phố"],
                relativePath: "builtin/luts/cool_cinema.cube",
                sha256: "builtin",
                fileSizeBytes: 0,
                metadata: AssetTechnicalMetadata(defaultParameters: ["intensity": 0.75])
            ),
            AssetEntry(
                id: "builtin:tpl-short-9x16",
                kind: .template,
                name: "Short 9:16 Bán Hàng Nhanh",
                summary: "Khuôn 9:16 gồm Hook 2 giây, A-Roll co giãn, BGM lặp và CTA",
                tags: ["template", "khuôn", "9:16", "tiktok", "shorts", "bán hàng", "reels"],
                relativePath: "builtin/templates/short_9x16.json",
                sha256: "builtin",
                fileSizeBytes: 0,
                metadata: AssetTechnicalMetadata(
                    durationSec: 22.0,
                    aspectRatio: "9:16",
                    resolution: PixelSize(width: 1080, height: 1920),
                    templateSummary: TemplateSummaryMetadata(category: .projectBlueprint, slotCount: 4)
                )
            ),
            AssetEntry(
                id: "builtin:tpl-talking-head-16x9",
                kind: .template,
                name: "Talking-Head 16:9 Kiến Thức",
                summary: "Khuôn ngang 16:9 bám mặt Auto-Reframe và tiêu đề mở đầu",
                tags: ["template", "khuôn", "16:9", "talking-head", "youtube", "kiến thức"],
                relativePath: "builtin/templates/talking_head_16x9.json",
                sha256: "builtin",
                fileSizeBytes: 0,
                metadata: AssetTechnicalMetadata(
                    durationSec: 45.0,
                    aspectRatio: "16:9",
                    resolution: PixelSize(width: 1920, height: 1080),
                    templateSummary: TemplateSummaryMetadata(category: .projectBlueprint, slotCount: 3)
                )
            ),
            AssetEntry(
                id: "builtin:trans-dissolve",
                kind: .transition,
                name: "Chuyển Cảnh Mờ Dần",
                summary: "Chuyển cảnh hòa tan mượt mà giữa hai đoạn video",
                tags: ["chuyển cảnh", "dissolve", "mờ", "transition"],
                relativePath: "builtin/transitions/dissolve.json",
                sha256: "builtin",
                fileSizeBytes: 0,
                metadata: AssetTechnicalMetadata(durationSec: 0.5, defaultParameters: ["duration": 0.5])
            ),
            AssetEntry(
                id: "builtin:trans-dip-black",
                kind: .transition,
                name: "Chuyển Cảnh Đen",
                summary: "Nháy tối chuyển chương rõ ràng cho video kể chuyện",
                tags: ["chuyển cảnh", "dip", "black", "đen", "transition"],
                relativePath: "builtin/transitions/dip_to_black.json",
                sha256: "builtin",
                fileSizeBytes: 0,
                metadata: AssetTechnicalMetadata(durationSec: 0.5, defaultParameters: ["duration": 0.5])
            ),
            AssetEntry(
                id: "builtin:elem-karaoke-vn",
                kind: .element,
                name: "Phụ Đề Karaoke Tiếng Việt",
                summary: "Hộp nhấn từng từ phong cách CapCut / TikTok",
                tags: ["phụ đề", "karaoke", "tiếng việt", "captions", "element"],
                relativePath: "builtin/elements/karaoke_vn.json",
                sha256: "builtin",
                fileSizeBytes: 0,
                metadata: AssetTechnicalMetadata(aspectRatio: "9:16")
            ),
        ]
    )
}

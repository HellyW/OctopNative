import Foundation

/// Voices of the realtime model (`qwen-audio-3.1-realtime-flash`).
/// The list is fixed: the realtime model refuses some TTS voice names,
/// so it is not fetched from the server.
struct CallVoice: Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var style: String
    var isFemale: Bool
    var isEnglish: Bool

    var detail: String {
        style + " · " + (isFemale ? "女声" : "男声")
    }
}

enum CallVoices {
    static let all: [CallVoice] = [
        CallVoice(id: "longanqian_v3.1", name: "安倩", style: "亲切自然", isFemale: true, isEnglish: false),
        CallVoice(id: "longanhuan_v3.1", name: "安欢", style: "活泼开朗", isFemale: true, isEnglish: false),
        CallVoice(id: "longanlingxin_v3.1", name: "灵心", style: "温柔陪伴", isFemale: true, isEnglish: false),
        CallVoice(id: "longanfengyue_v3.1", name: "风悦", style: "舒缓治愈", isFemale: true, isEnglish: false),
        CallVoice(id: "xiaxiaochen_v3.1", name: "夏小晨", style: "清甜少女", isFemale: true, isEnglish: false),
        CallVoice(id: "longanyuanfei_v3.1", name: "贵妃", style: "傲娇俏皮", isFemale: true, isEnglish: false),
        CallVoice(id: "xunanchuan_v3.1", name: "南川", style: "磁性低沉", isFemale: false, isEnglish: false),
        CallVoice(id: "longanlang_v3.1", name: "安朗", style: "沉稳可靠", isFemale: false, isEnglish: false),
        CallVoice(id: "longanyang_v3.1", name: "安洋", style: "阳光少年", isFemale: false, isEnglish: false),
        CallVoice(id: "libai_v3.1", name: "李白", style: "诗仙豪放", isFemale: false, isEnglish: false),
        CallVoice(id: "Emily_v3.1", name: "Emily", style: "英式英语", isFemale: true, isEnglish: true),
        CallVoice(id: "Andy_v3.1", name: "Andy", style: "美式英语", isFemale: false, isEnglish: true),
    ]

    static let defaultID = "longanqian_v3.1"

    static func find(_ id: String?) -> CallVoice? {
        guard let id else { return nil }
        return all.first { $0.id == id }
    }

    /// A known voice id, else the default (stored ids from an older
    /// catalog fall back instead of breaking the call).
    static func knownID(_ id: String?) -> String {
        find(id)?.id ?? defaultID
    }
}

import Foundation

enum HotkeyOption: String, Codable, CaseIterable, Identifiable {
    case optionS = "option_s"
    case optionD = "option_d"
    case controlShiftSpace = "ctrl_shift_space"
    case rightOption = "right_option"
    case fnKey = "fn_key"
    case rightCommand = "right_command"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .optionS: return "Option + S (⌥ S，免输入监控·推荐)"
        case .optionD: return "Option + D (⌥ D，免输入监控)"
        case .controlShiftSpace: return "Control + Shift + 空格 (⌃⇧ Space)"
        case .rightOption: return "右 Option (右 ⌥，需输入监控)"
        case .fnKey: return "Fn / 地球键 (🌐，需输入监控)"
        case .rightCommand: return "右 Command (右 ⌘，需输入监控)"
        }
    }

    var shortBadge: String {
        switch self {
        case .optionS: return "⌥ S"
        case .optionD: return "⌥ D"
        case .controlShiftSpace: return "⌃⇧ Space"
        case .rightOption: return "右 ⌥"
        case .fnKey: return "Fn"
        case .rightCommand: return "右 ⌘"
        }
    }

    var isCarbonCombo: Bool {
        switch self {
        case .optionS, .optionD, .controlShiftSpace: return true
        case .rightOption, .fnKey, .rightCommand: return false
        }
    }
}

enum TriggerMode: String, Codable, CaseIterable, Identifiable {
    case holdToTalk = "hold"
    case toggle = "toggle"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .holdToTalk: return "按住说话，松开转写（推荐）"
        case .toggle: return "按一下开始，再按一下结束"
        }
    }
}

enum LanguageMode: String, Codable, CaseIterable, Identifiable {
    case autoBilingual = "auto"
    case chinese = "zh"
    case english = "en"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .autoBilingual: return "中英混合自动（推荐）"
        case .chinese: return "仅中文（普通话）"
        case .english: return "仅英文（English）"
        }
    }

    var shortName: String {
        switch self {
        case .autoBilingual: return "中/英自动"
        case .chinese: return "中文"
        case .english: return "English"
        }
    }
}

enum PolishStyle: String, Codable, CaseIterable, Identifiable {
    case clean = "clean"
    case formal = "formal"
    case concise = "concise"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .clean: return "自然清理（去口癖、加标点、修口误）"
        case .formal: return "书面正式（适合邮件、文档）"
        case .concise: return "简洁精炼（提炼要点、去除冗余）"
        }
    }

    var shortName: String {
        switch self {
        case .clean: return "自然清理"
        case .formal: return "书面正式"
        case .concise: return "简洁精炼"
        }
    }
}

struct ModelOption: Identifiable, Hashable {
    let id: String
    let name: String
    let sizeHint: String
    let note: String
}

enum LocalModelCatalog {
    static let asrModels: [ModelOption] = [
        ModelOption(
            id: "mlx-community/Qwen3-ASR-1.7B-4bit",
            name: "Qwen3-ASR 1.7B (4-bit)",
            sizeHint: "~1.1 GB",
            note: "推荐：中英混说准确率极高，M4 上毫秒级响应"
        ),
        ModelOption(
            id: "mlx-community/Qwen3-ASR-0.6B-4bit",
            name: "Qwen3-ASR 0.6B (4-bit)",
            sizeHint: "~450 MB",
            note: "轻量极速：内存占用最低，下载最快"
        ),
        ModelOption(
            id: "mlx-community/Qwen3-ASR-1.7B-8bit",
            name: "Qwen3-ASR 1.7B (8-bit)",
            sizeHint: "~2.0 GB",
            note: "高精版：接近无损量化，适合追求极致准确率"
        )
    ]

    static let polishModels: [ModelOption] = [
        ModelOption(
            id: "mlx-community/Qwen2.5-1.5B-Instruct-4bit",
            name: "Qwen2.5 1.5B Instruct (4-bit)",
            sizeHint: "~0.9 GB",
            note: "推荐：去口癖与标点速度极快（~0.25s），无思考冗余"
        ),
        ModelOption(
            id: "mlx-community/Qwen2.5-3B-Instruct-4bit",
            name: "Qwen2.5 3B Instruct (4-bit)",
            sizeHint: "~1.8 GB",
            note: "进阶：长段语音的逻辑梳理与口误修正能力更强"
        )
    ]
}

struct AppSettings: Codable, Equatable {
    var hotkey: HotkeyOption = .optionS
    var triggerMode: TriggerMode = .holdToTalk
    var languageMode: LanguageMode = .autoBilingual
    var polishEnabled: Bool = true
    var polishStyle: PolishStyle = .clean
    var asrModel: String = "mlx-community/Qwen3-ASR-1.7B-4bit"
    var polishModel: String = "mlx-community/Qwen2.5-1.5B-Instruct-4bit"
    var useHFMirror: Bool = true
    var autoPaste: Bool = true
    var restoreClipboard: Bool = true
    var soundFeedback: Bool = true
    var hotwords: [String] = ["Typeless", "Antigravity", "MLX", "SwiftUI"]
    var serverPort: Int = 18765

    private static let storageKey = "TypelessLocal.AppSettings.v1"

    static func load() -> AppSettings {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings()
        }
        return decoded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }
}

struct DictationRecord: Codable, Identifiable, Equatable {
    let id: UUID
    let timestamp: Date
    let rawText: String
    let finalText: String
    let language: String
    let wasPolished: Bool
    let polishStyle: String
    let audioDurationSec: Double
    let asrMs: Int
    let polishMs: Int

    var totalMs: Int { asrMs + polishMs }
}

enum AppPhase: Equatable {
    case idle
    case recording(startDate: Date)
    case transcribing
    case polishing
    case completed(preview: String, autoPasted: Bool)
    case error(message: String)

    var isBusy: Bool {
        switch self {
        case .recording, .transcribing, .polishing:
            return true
        default:
            return false
        }
    }
}

struct EngineHealth: Codable, Equatable {
    let status: String
    let asrModel: String
    let asrLoaded: Bool
    let polishModel: String
    let polishLoaded: Bool
    let loadingState: String
    let loadingMessage: String
    let hfEndpoint: String
    let lastError: String?

    enum CodingKeys: String, CodingKey {
        case status
        case asrModel = "asr_model"
        case asrLoaded = "asr_loaded"
        case polishModel = "polish_model"
        case polishLoaded = "polish_loaded"
        case loadingState = "loading_state"
        case loadingMessage = "loading_message"
        case hfEndpoint = "hf_endpoint"
        case lastError = "last_error"
    }
}

struct TranscribeResponse: Codable {
    let rawText: String
    let text: String
    let language: String
    let wasPolished: Bool
    let asrMs: Int
    let polishMs: Int
    let totalMs: Int
    let audioDurationSec: Double

    enum CodingKeys: String, CodingKey {
        case rawText = "raw_text"
        case text
        case language
        case wasPolished = "was_polished"
        case asrMs = "asr_ms"
        case polishMs = "polish_ms"
        case totalMs = "total_ms"
        case audioDurationSec = "audio_duration_sec"
    }
}

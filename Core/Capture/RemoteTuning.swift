import Foundation

/// The detection tuning the server broadcasts to every app (`GET /v1/config`,
/// the server's `config/tuning.json`), so it can change without a build.
/// Every field is optional: what's missing, out of range or misspelt keeps the
/// built-in default. A setting changed in Settings → Developer on this device
/// wins over it until Reset tuning. Stored in the App Group, so the Safari
/// handler reads the same values.
struct RemoteTuning: Codable, Equatable {
    struct Stage2: Codable, Equatable {
        /// "off", "flags", "always" or "freepik" (stage 2 only).
        var mode: String?
        /// `Stage2Model` raw value: "freepik" or "mobilenet".
        var model: String?
        var twoCrops: Bool?
        var neuralEngineOnly: Bool?
        /// 0 to 1.
        var suggestiveWeight: Double?
        /// 1.7.6 (Nov 27, field testing): Freepik's P(neutral) on the crop the add-on or the
        /// swimsuit label peaked on, at or above `neutralOverrulesFrom` (0 to 1, 0.95), overrules
        /// that signal. On by default; only with Freepik as the stage 2 model. Windows reads both too.
        var neutralOverrules: Bool?
        var neutralOverrulesFrom: Double?
        /// 1.7.9 (Nov 30, field testing): screen share's stage 2 explicit part (Freepik's
        /// medium + high) counts only when Marqo's best crop reaches this (0 to 1, 0.15; 0
        /// turns the gate off), as Safari's closer look counts from Marqo 0.15. Windows
        /// reads it too, on the region the closer look judged.
        var explicitMarqoFloor: Double?
        /// 1.7.9: screen share's stage 2 at Urgent needs Marqo at Concerning on the same crop,
        /// else just under Urgent (on by default; Safari reads `safari.urgentNeedsBoth`).
        /// Windows reads it too.
        var urgentNeedsBoth: Bool?
        /// 1.7.9: screen share's stage 2 suggestive class counts (off by default, as in
        /// Safari). iOS only: Windows counts its P(low), having no swimsuit label.
        var lowCounts: Bool?
        /// Dec 7, 2026 (battery): in "always" mode, stage 2 isn't run on a frame where Marqo
        /// stayed under `explicitMarqoFloor` on every crop, since its explicit score would count
        /// for nothing there (`Stage2Rules.explicit`). On by default; iOS and Mac. A field of its
        /// own, not a new `mode`, because builds before it read an unknown mode as "flags".
        var skipUnderFloor: Bool?
        /// Dec 21, 2026: the head's verdict (`FreepikHead`) drops screen share flags it disagrees with. Off by default;
        /// its verdict is logged either way. Windows and Android read all three.
        var headVeto: Bool?
        /// 0 to 1: the head's cut at Medium and at High, in place of the head file's own.
        var headMedium: Double?
        var headHigh: Double?
    }

    struct Stage1: Codable, Equatable {
        /// "tiles" or "pictures".
        var crops: String?
        var fineGrid: Bool?
        /// Whether the soulair-vision add-on runs and counts (Windows shares the field).
        var soulairVision: Bool?
        /// Screen share: the built-in NSFW model runs; Sensitive Content Analysis
        /// runs; how the explicit image score combines lovoo and Marqo
        /// (`ExplicitScore`: lovoo, both, strict, marqo).
        var nsfwModel: Bool?
        var sensitive: Bool?
        var explicit: String?
        /// 0 to 1 (0.20): the soulair-vision add-on's swimwear or underwear output Vision's
        /// swimsuit label needs before it counts (`CaptureDefaults.swimsuitLabel`);
        /// 0 lets the label count alone. iOS only: Windows has no such label.
        var swimsuitLabelSupport: Double?
        /// Dec 7, 2026 (battery): screen share runs Marqo and the add-on on the Neural Engine and
        /// CPU only, as `stage2.neuralEngineOnly` does for stage 2. Off by default until measured.
        var neuralEngineOnly: Bool?
    }

    /// The Safari handler's stage 1: the same switches, and whether images are
    /// also classified in tiles; and its optional closer look (Freepik on what
    /// the explicit image score sends it, as on Windows).
    struct Safari: Codable, Equatable {
        var tiles: Bool?
        var nsfwModel: Bool?
        var sensitive: Bool?
        var soulairVision: Bool?
        var explicit: String?
        /// Freepik decides the explicit score of an image whose explicit image
        /// score reaches `closerLookGate`. Off by default from Nov 10, on from 1.7.6 (Nov 27).
        var closerLook: Bool?
        /// 0 to 1 (0.15; 0.05 in 1.6.8 and 1.6.9).
        var closerLookGate: Double?
        /// Freepik at Urgent needs Marqo at the concerning cut-off, else just
        /// under Urgent (on by default, 1.7.0; Windows reads `stage2.urgentNeedsBoth`).
        var urgentNeedsBoth: Bool?
        /// "cpu" (the default) or "all": the compute units Freepik loads with.
        var closerLookUnits: String?
        /// Free Freepik after each closer look instead of keeping it while the handler lives.
        var closerLookRelease: Bool?
        /// The gate compares Marqo's whole-image score, not its best crop (on by default, 1.6.8).
        var closerLookGateWhole: Bool?
        /// Vision's swimsuit label takes the add-on's support from the whole image,
        /// not its best crop (on by default, 1.6.8). iOS only: Windows has no such label.
        var labelSupportWhole: Bool?
        /// The add-on's own outputs count from the whole image, not its best crop
        /// (on by default, 1.6.8). iOS only so far: Windows has no tiles.
        var addOnWhole: Bool?
        /// 1.7.6 (Nov 27, field testing): Freepik's P(neutral) at or above `neutralOverrulesFrom`
        /// (0 to 1, 0.95) overrules the add-on and the swimsuit label on the same image. On by default.
        var neutralOverrules: Bool?
        var neutralOverrulesFrom: Double?
        /// Under the gate, from `safariCloserLookUnderGateFrom`, Freepik looks only to log
        /// (`s2under=`). Off by default from 1.7.6, when the closer look went on for everyone.
        var closerLookLogUnder: Bool?
        /// 1.7.10: days an image Safari reported isn't reported again (7; 0 off, at most 60).
        var reportedImageDays: Double?
        /// Dec 21, 2026: the head on Safari's images, as `stage2.headVeto`, `headMedium` and `headHigh` for screen share.
        var headVeto: Bool?
        var headMedium: Double?
        var headHigh: Double?
    }

    /// One sensitivity level's cut-offs. The user's level is still chosen by
    /// the preset pair the server stores for them; these are what it scores at.
    struct Level: Codable, Equatable {
        var digest: Double?
        var urgent: Double?
        var suggestiveDigest: Double?
        var suggestiveUrgent: Double?
        /// The soulair-vision add-on's own pair (Windows shares the fields).
        var soulairVisionDigest: Double?
        var soulairVisionUrgent: Double?
        /// The add-on's revealing output's own pair, High only (Windows shares the fields).
        var soulairVisionRevealingDigest: Double?
        var soulairVisionRevealingUrgent: Double?
    }

    struct Levels: Codable, Equatable {
        var low: Level?
        var medium: Level?
        var high: Level?
    }

    /// A stage 2 model the server defines, or changes (a built-in id). Its
    /// bundle comes from manifest slot `slot`, named `name`.
    struct Model: Codable, Equatable {
        /// Lowercase letters, digits and dashes, up to 24.
        var id: String?
        /// Letters and digits, up to 40: the manifest name and file prefix.
        var name: String?
        /// The manifest slot (`GET /v1/model?slot=`), lowercase letters, digits and dashes.
        var slot: String?
        /// Up to 16 characters, for the Developer picker.
        var title: String?
        /// The model's labels onto "neutral", "low", "medium" or "high".
        var classes: [String: String]?
        /// 0 to 1: the suggestive weight with this model, before the stage 2 setting.
        var suggestiveWeight: Double?
        /// One line for the Developer page, up to 300 characters.
        var note: String?
    }

    struct Keywords: Codable, Equatable {
        /// Replaces keywords.txt when present.
        var explicit: [String]?
        /// Replaces keywords-context.txt when present.
        var context: [String]?
        /// 1.7.7 (field testing): a listed word in text counts only in the address,
        /// an explicit word in a search, or a pair with an image's support. Default true;
        /// false counts an explicit word anywhere, as before. Windows reads it too.
        var needSupport: Bool?
    }

    /// Free text naming this revision, shown in Developer and the log.
    var version: String?
    var stage2: Stage2?
    var stage1: Stage1?
    var safari: Safari?
    /// 1 to 5.
    var sampleIntervalSeconds: Double?
    /// 0 (never) to 120: how often a still screen is scored again.
    var stillRecheckSeconds: Double?
    /// A lone capture at Urgent isn't reported (until 1.7.6 it went in for review; Windows shares the field).
    var urgentNeedsTwoCaptures: Bool?
    /// A lone capture at review level isn't reported (Windows shares the field).
    var reviewNeedsTwoCaptures: Bool?
    /// Only the next capture confirms a held one: a clean capture between drops the hold
    /// (1.7.11; Windows shares the field).
    var nextCaptureConfirms: Bool?
    /// 0 to 600: groups what partners are sent, not the on-device warning.
    var episodeWindowSeconds: Double?
    /// 0 to 120: Sunshine Shield (Mac, Windows) doesn't go up again for this long after it was closed; what's seen
    /// meanwhile is reported as usual. Windows reads it too.
    var shieldWindowMinutes: Double?
    var levels: Levels?
    var keywords: Keywords?
    /// Models added to, or changing, the built-in ones.
    var models: [Model]?

    static let stage2Modes: Set<String> = ["off", "flags", "always", "freepik"]
    static let stage1Crops: Set<String> = ["tiles", "pictures"]
    static let closerLookUnits: Set<String> = ["cpu", "all"]
    static let maxKeywords = 200

    /// A copy with every unusable value dropped.
    func validated() -> RemoteTuning {
        var tuning = self
        func unit(_ value: Double?) -> Double? { value.flatMap { (0...1).contains($0) ? $0 : nil } }
        func matches(_ value: String?, _ pattern: String) -> String? {
            value.flatMap { $0.range(of: pattern, options: .regularExpression) != nil ? $0 : nil }
        }
        // Models first: stage2.model may name one. Not via Stage2Model, which reads this.
        tuning.models = tuning.models.map { models in
            models.compactMap { model -> Model? in
                var model = model
                model.id = matches(model.id, "^[a-z0-9-]{1,24}$")
                model.name = matches(model.name, "^[A-Za-z0-9]{1,40}$")
                model.slot = matches(model.slot, "^[a-z0-9-]{1,40}$")
                model.title = model.title.map { String($0.prefix(16)) }
                model.classes = model.classes?.filter { Stage2Model.scale.contains($0.value) }
                model.suggestiveWeight = unit(model.suggestiveWeight)
                model.note = model.note.map { String($0.prefix(300)) }
                guard model.id != nil, model.name != nil, model.slot != nil, model.classes?.isEmpty == false else {
                    return nil
                }
                return model
            }
        }
        let modelIDs = Set(Stage2Model.builtIn.map(\.id) + (tuning.models ?? []).compactMap(\.id))
        if var stage2 = tuning.stage2 {
            stage2.mode = stage2.mode.flatMap { Self.stage2Modes.contains($0) ? $0 : nil }
            stage2.model = stage2.model.flatMap { modelIDs.contains($0) ? $0 : nil }
            stage2.suggestiveWeight = unit(stage2.suggestiveWeight)
            stage2.neutralOverrulesFrom = unit(stage2.neutralOverrulesFrom)
            stage2.explicitMarqoFloor = unit(stage2.explicitMarqoFloor)
            stage2.headMedium = unit(stage2.headMedium)
            stage2.headHigh = unit(stage2.headHigh)
            tuning.stage2 = stage2
        }
        // Each nested value is copied out, fixed and put back: assigning through
        // `tuning.x?.y` while reading `tuning.x` in the same statement is an
        // exclusivity violation (the Oct 24 build failed on it).
        if var stage1 = tuning.stage1 {
            stage1.crops = stage1.crops.flatMap { Self.stage1Crops.contains($0) ? $0 : nil }
            stage1.explicit = stage1.explicit.flatMap { ExplicitScore(rawValue: $0) == nil ? nil : $0 }
            stage1.swimsuitLabelSupport = unit(stage1.swimsuitLabelSupport)
            tuning.stage1 = stage1
        }
        if var safari = tuning.safari {
            safari.explicit = safari.explicit.flatMap { ExplicitScore(rawValue: $0) == nil ? nil : $0 }
            safari.closerLookGate = unit(safari.closerLookGate)
            safari.neutralOverrulesFrom = unit(safari.neutralOverrulesFrom)
            safari.headMedium = unit(safari.headMedium)
            safari.headHigh = unit(safari.headHigh)
            safari.closerLookUnits = safari.closerLookUnits.flatMap { Self.closerLookUnits.contains($0) ? $0 : nil }
            safari.reportedImageDays = safari.reportedImageDays.flatMap { $0.isFinite && (0...60).contains($0) ? $0 : nil }
            tuning.safari = safari
        }
        tuning.sampleIntervalSeconds = tuning.sampleIntervalSeconds.flatMap { (1...5).contains($0) ? $0 : nil }
        tuning.stillRecheckSeconds = tuning.stillRecheckSeconds.flatMap { (0...120).contains($0) ? $0 : nil }
        tuning.episodeWindowSeconds = tuning.episodeWindowSeconds.flatMap { (0...600).contains($0) ? $0 : nil }
        func level(_ level: Level?) -> Level? {
            guard var level else { return nil }
            level.digest = unit(level.digest)
            level.urgent = unit(level.urgent)
            if let digest = level.digest, let urgent = level.urgent, digest > urgent {
                level.digest = nil
                level.urgent = nil
            }
            level.suggestiveDigest = unit(level.suggestiveDigest)
            level.suggestiveUrgent = unit(level.suggestiveUrgent)
            if let digest = level.suggestiveDigest, let urgent = level.suggestiveUrgent, digest >= urgent {
                level.suggestiveDigest = nil
                level.suggestiveUrgent = nil
            }
            level.soulairVisionDigest = unit(level.soulairVisionDigest)
            level.soulairVisionUrgent = unit(level.soulairVisionUrgent)
            if let digest = level.soulairVisionDigest, let urgent = level.soulairVisionUrgent, digest >= urgent {
                level.soulairVisionDigest = nil
                level.soulairVisionUrgent = nil
            }
            level.soulairVisionRevealingDigest = unit(level.soulairVisionRevealingDigest)
            level.soulairVisionRevealingUrgent = unit(level.soulairVisionRevealingUrgent)
            if let digest = level.soulairVisionRevealingDigest, let urgent = level.soulairVisionRevealingUrgent, digest >= urgent {
                level.soulairVisionRevealingDigest = nil
                level.soulairVisionRevealingUrgent = nil
            }
            return level
        }
        if var levels = tuning.levels {
            levels.low = level(levels.low)
            levels.medium = level(levels.medium)
            levels.high = level(levels.high)
            tuning.levels = levels
        }
        func words(_ list: [String]?) -> [String]? {
            list.map { words in
                Array(words
                    .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                    .filter { !$0.isEmpty && $0.count <= 40 && !$0.hasPrefix("#") }
                    .prefix(Self.maxKeywords))
            }
        }
        if var keywords = tuning.keywords {
            keywords.explicit = words(keywords.explicit)
            keywords.context = words(keywords.context)
            tuning.keywords = keywords
        }
        return tuning
    }

    func level(_ level: SensitivityLevel) -> Level? {
        switch level {
        case .low: return levels?.low
        case .medium: return levels?.medium
        case .high: return levels?.high
        }
    }
}

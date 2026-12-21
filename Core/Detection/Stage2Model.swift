import Foundation

/// A model stage 2 can run, chosen in Settings → Developer or by the server's
/// tuning (`stage2.model`). Freepik and MobileNet are built in; the tuning's
/// `models` list can add more, or change a built-in one by giving its id, so
/// a new model needs a bundle, a manifest slot and a tuning entry, not a build.
/// Each is downloaded from its server manifest slot.
struct Stage2Model: Hashable {
    /// Stable id: the Developer setting, `stage2.model`, task and defaults keys.
    let id: String
    /// The model's name in the server manifest and its files.
    let modelName: String
    /// `GET /v1/model?slot=`.
    let serverSlot: String
    let title: String
    /// The model's class labels onto Freepik's scale ("neutral", "low",
    /// "medium", "high"); labels it doesn't list count for nothing.
    let classes: [String: String]
    /// The suggestive weight this model starts at, before the stage 2 setting.
    let suggestiveWeight: Double?
    /// One line for the Developer page.
    let note: String

    var rawValue: String { id }

    static func == (lhs: Stage2Model, rhs: Stage2Model) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Freepik's graded EVA02 (448 px, about 87 MB): neutral / low / medium / high.
    static let freepik = Stage2Model(
        id: "freepik", modelName: "FreepikNSFW", serverSlot: "stage2", title: "Freepik",
        classes: ["neutral": "neutral", "low": "low", "medium": "medium", "high": "high"],
        suggestiveWeight: nil,
        note: "Freepik (EVA02, 448 px): about 87 MB to download and about 200 MB in memory on an iPhone. Classes neutral, low (suggestive), medium and high."
    )

    /// GantMan's MobileNetV2 1.4 (224 px, about 12 MB): drawings / hentai /
    /// neutral / porn / sexy.
    static let mobilenet = Stage2Model(
        id: "mobilenet", modelName: "MobileNetNSFW", serverSlot: "mobilenet", title: "MobileNet",
        classes: ["neutral": "neutral", "drawings": "neutral", "sexy": "low", "porn": "high", "hentai": "high"],
        suggestiveWeight: nil,
        note: "MobileNet (224 px): about 12 MB to download. Classes neutral, drawings (counted as neutral), sexy (counted as low), porn and hentai (counted as high)."
    )

    /// The soulair-vision add-on (Marqo with the head the Windows client uses,
    /// about 11 MB): a stage 1 signal, not a stage 2 choice, so it's in
    /// neither `builtIn` nor `allCases`. It shares stage 2's download, keys and
    /// Developer readout; its compiled copy lives in the App Group
    /// (`SoulairVisionModel`), so the Safari handler can load it.
    static let soulairVision = Stage2Model(
        id: "soulair-vision", modelName: "SoulairVision", serverSlot: "soulair-vision", title: "Sunshine vision",
        classes: [:], suggestiveWeight: nil,
        note: "The Sunshine vision add-on (Marqo ViT-Tiny with Sunshine's trained head, 384 px): about 11 MB to download."
    )

    /// The head on Freepik's features (`FreepikHead`, about 1.6 MB): not a Core ML model and not a stage 2 choice,
    /// so it's in neither `builtIn` nor `allCases`. It shares stage 2's download, keys and Developer readout; its file
    /// lives in the App Group (`FreepikHeadFile`), where the Safari handler reads it.
    static let freepikHead = Stage2Model(
        id: "freepik-head", modelName: "FreepikHead", serverSlot: "freepik-head", title: "Freepik head",
        classes: [:], suggestiveWeight: nil,
        note: "The head on Freepik's features: about 1.6 MB to download."
    )

    static let builtIn = [freepik, mobilenet]
    static let scale: Set<String> = ["neutral", "low", "medium", "high"]

    /// The built-in models with the server tuning's entries over them (same id
    /// replaces, a new id is added after), in that order.
    static var allCases: [Stage2Model] {
        var models = builtIn
        for definition in CaptureDefaults.remoteTuning.models ?? [] {
            guard let model = Stage2Model(definition) else { continue }
            if let index = models.firstIndex(of: model) {
                models[index] = model
            } else {
                models.append(model)
            }
        }
        return models
    }

    init?(rawValue: String) {
        guard let model = Self.allCases.first(where: { $0.id == rawValue }) else { return nil }
        self = model
    }

    /// A server-defined model, from a validated tuning entry.
    init?(_ definition: RemoteTuning.Model) {
        guard let id = definition.id, let name = definition.name, let slot = definition.slot,
              let classes = definition.classes, !classes.isEmpty else { return nil }
        let base = Self.builtIn.first { $0.id == id }
        let title = definition.title ?? base?.title ?? id
        let mapping = classes.keys.sorted().map { "\($0) as \(classes[$0] ?? "")" }.joined(separator: ", ")
        let generated = "\(title) (from the server's tuning): classes \(mapping)."
        self.init(
            id: id, modelName: name, serverSlot: slot, title: title,
            classes: classes, suggestiveWeight: definition.suggestiveWeight,
            note: definition.note ?? base?.note ?? generated
        )
    }

    private init(
        id: String, modelName: String, serverSlot: String, title: String,
        classes: [String: String], suggestiveWeight: Double?, note: String
    ) {
        self.id = id
        self.modelName = modelName
        self.serverSlot = serverSlot
        self.title = title
        self.classes = classes
        self.suggestiveWeight = suggestiveWeight
        self.note = note
    }

    /// The defaults key for this model's copy of `base`. Freepik keeps the
    /// keys it had before there were two models, so its install carries over.
    func key(_ base: String) -> String {
        id == "freepik" ? base : "\(base).\(id)"
    }
}

    // What the lifted members use from the rest of ScreenCaptureManager, declared with the same types (only the
    // types matter here). When a lifted member starts using another stored property or helper, declare it here.
    private let processingQueue = DispatchQueue(label: "processing")
    private var lastAnalyzedCells: [UInt8]?
    private var detectionInFlight = false
    weak var eventSink: EventSink?
    private var backoffActive = false
    // shortcutStartSharing (1.7.7).
    enum BroadcastState: String {
        case idle, starting, active, stopping, paused, interrupted, failed
    }
    private(set) var broadcastState: BroadcastState = .idle
    var isCapturing: Bool { broadcastState == .active }
    @discardableResult private func consumeLaunchIntents() -> Bool { false }
    private static var appStateName: String { "" }
    static let shortcutWaitSteps = 250
    static let shortcutStepNanoseconds: UInt64 = 100_000_000
    static let shortcutPromptSteps = 10
    static let shortcutSettleSteps = 10
    static let shortcutForwardSteps = 30
    var showSwipeBackHint = false
    private(set) var shortcutCover = false
    private var shortcutCoverID = UUID()
    private(set) var shortcutQuestion: String?
    private var shareStartedAt: Date?
    // appDidEnterBackground (1.7.13).
    private var stream: AnyObject?
    private var pickerAttempt = UUID()
    private func transition(to state: BroadcastState) {}
    func releaseModels(reason: String, includingDetector: Bool = true) {}

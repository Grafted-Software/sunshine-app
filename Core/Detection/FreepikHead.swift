import Foundation

// Foundation only, so `scripts/linux-typecheck/check.sh` can run this file's tests on Linux
// (`scripts/linux-typecheck/tests/FreepikHead/main.swift`).

/// The head: a small network on Freepik's own features that gives a second opinion on a picture that would be
/// reported (Dec 21, 2026). It reads the 768 numbers Freepik's classifier sees, so it costs no extra model run, and
/// says how likely the picture is to sit on each rung of the content ladder, 0 (nothing) to 5 (explicit). At Medium
/// and High a flag it scores under the level's cut is one it would drop.
///
/// It always logs what it would do. It drops flags only with Developer → Head can drop flags on, or the tuning's
/// `stage2.headVeto` / `safari.headVeto`; all are off by default, and then detection works as it does without a head.
/// No verdict (no head file, a Freepik without the feature output, MobileNet, a picture with no closer look) never
/// drops anything.
///
/// The weights and their cuts are one file in the server's `freepik-head` slot (`scripts/pack-head.py`), so a new
/// head needs no app update. Windows and Android read the same file (`windows/src/core/head.rs`): keep the two in step.
struct FreepikHead {
    static let rungs = 6
    private static let magic = Data("SUNHEAD1".utf8)

    /// A level's rule, from the head's file: a flag stays when the rungs from `fromRung` up add up to `cut`. A flag at
    /// Urgent whose Marqo score reaches `bypassMarqo` too is never dropped.
    struct LevelRule: Decodable, Equatable {
        let fromRung: Int
        var cut: Double
        let bypassMarqo: Double

        fileprivate var valid: Bool {
            (1..<FreepikHead.rungs).contains(fromRung) && (0...1).contains(cut) && (0...1).contains(bypassMarqo)
        }

        /// The rungs this rule adds up.
        func sum(_ rungs: [Double]) -> Double { rungs[fromRung...].reduce(0, +) }

        /// What the head says about a picture that scored `score` (after every other rule), with Marqo's score on it.
        func judge(_ rungs: [Double], score: Double, marqo: Double, digest: Double, urgent: Double) -> Verdict {
            let sum = sum(rungs)
            let outcome: Outcome
            if score < digest {
                outcome = .quiet
            } else if sum >= cut {
                outcome = .keep
            } else if score >= urgent, marqo >= bypassMarqo {
                outcome = .bypass
            } else {
                outcome = .drop
            }
            return Verdict(rungs: rungs, score: sum, cut: cut, outcome: outcome)
        }
    }

    enum Outcome: String {
        /// The picture wouldn't be reported, so there's nothing to drop.
        case quiet
        /// It agrees with the flag.
        case keep
        /// It doesn't, but both models are at Urgent.
        case bypass
        /// It would drop the flag (and does, with the veto on).
        case drop
    }

    struct Verdict: Equatable {
        let rungs: [Double]
        let score: Double
        let cut: Double
        let outcome: Outcome

        /// `0.912/0.050/0.020/0.010/0.005/0.003`.
        var rungsDescription: String { rungs.map(FreepikHead.format).joined(separator: "/") }

        /// ` head=0.912/0.050/0.020/0.010/0.005/0.003 head-score=0.018 head-cut=0.219 head-says=drop`.
        var logDescription: String {
            " head=\(rungsDescription) head-score=\(FreepikHead.format(score))"
                + " head-cut=\(FreepikHead.format(cut)) head-says=\(outcome.rawValue)"
        }
    }

    static func format(_ value: Double) -> String { String(format: "%.3f", value) }

    let version: String
    let medium: LevelRule?
    let high: LevelRule?
    private let inputs: Int
    private let mu: [Float]
    private let sd: [Float]
    private let w1: [Float]
    private let b1: [Float]
    private let w2: [Float]
    private let b2: [Float]

    private struct Header: Decodable {
        struct Levels: Decodable {
            let medium: LevelRule?
            let high: LevelRule?
        }
        let version: String
        let inputs: Int
        let hidden: Int
        let outputs: Int
        let levels: Levels
    }

    /// The file: `SUNHEAD1`, a big-endian UInt32 header length, the JSON header, then little-endian Float32s
    /// (mu, sd, w1, b1, w2, b2). Nil when it isn't one.
    init?(data: Data) {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, bytes[0..<8].elementsEqual(Self.magic) else { return nil }
        let length = bytes[8..<12].reduce(0) { ($0 << 8) | Int($1) }
        guard length <= bytes.count - 12,
              let header = try? JSONDecoder().decode(Header.self, from: Data(bytes[12..<(12 + length)])),
              (1...4096).contains(header.inputs), (1...4096).contains(header.hidden), header.outputs == Self.rungs,
              header.levels.medium?.valid != false, header.levels.high?.valid != false else { return nil }
        let sizes = [
            header.inputs, header.inputs, header.hidden * header.inputs, header.hidden,
            Self.rungs * header.hidden, Self.rungs,
        ]
        var at = 12 + length
        guard bytes.count - at == sizes.reduce(0, +) * 4 else { return nil }
        var parts: [[Float]] = []
        for size in sizes {
            var part = [Float]()
            part.reserveCapacity(size)
            for _ in 0..<size {
                let bits = UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
                    | UInt32(bytes[at + 3]) << 24
                part.append(Float(bitPattern: bits))
                at += 4
            }
            guard part.allSatisfy(\.isFinite) else { return nil }
            parts.append(part)
        }
        guard parts[1].allSatisfy({ $0 > 0 }) else { return nil }
        version = header.version
        medium = header.levels.medium
        high = header.levels.high
        inputs = header.inputs
        mu = parts[0]
        sd = parts[1]
        w1 = parts[2]
        b1 = parts[3]
        w2 = parts[4]
        b2 = parts[5]
    }

    /// P(rung 0) to P(rung 5) for one picture's features; nil when they aren't this head's size, or not numbers.
    func rungs(_ features: [Float]) -> [Double]? {
        guard features.count == inputs else { return nil }
        var z = [Float](repeating: 0, count: inputs)
        for i in 0..<inputs {
            z[i] = (features[i] - mu[i]) / sd[i]
        }
        var hidden = [Double](repeating: 0, count: b1.count)
        for row in 0..<hidden.count {
            var sum = Double(b1[row])
            for i in 0..<inputs {
                sum += Double(w1[row * inputs + i] * z[i])
            }
            hidden[row] = 0.5 * sum * (1 + erf(sum / 2.0.squareRoot()))
        }
        var logits = [Double](repeating: 0, count: Self.rungs)
        for row in 0..<Self.rungs {
            var sum = Double(b2[row])
            for i in 0..<hidden.count {
                sum += Double(w2[row * hidden.count + i]) * hidden[i]
            }
            logits[row] = sum
        }
        guard logits.allSatisfy(\.isFinite), let top = logits.max() else { return nil }
        let raised = logits.map { exp($0 - top) }
        let total = raised.reduce(0, +)
        return raised.map { $0 / total }
    }
}

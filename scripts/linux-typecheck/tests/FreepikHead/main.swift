// Run by check.sh with Core/Detection/FreepikHead.swift (Foundation only): the head's file and its rule. The same
// small head and expected numbers as windows/src/core/head.rs, so the clients can't drift apart.
import Foundation

var failures = 0
func expect(_ condition: Bool, _ what: String, line: Int = #line) {
    if !condition {
        failures += 1
        print("FAILED (line \(line)): \(what)")
    }
}

let json = """
{"version":"t1","inputs":2,"hidden":2,"outputs":6,"levels":{
"medium":{"fromRung":3,"cut":0.25,"bypassMarqo":0.9},"high":{"fromRung":2,"cut":0.4,"bypassMarqo":0.8}}}
"""
let values: [Float] = [
    0.5, -0.5, // mu
    2.0, 0.5, // sd
    1.0, -0.5, 0.25, 0.75, // w1
    0.1, -0.2, // b1
    0.5, 0.0, -0.5, 0.25, 0.0, 1.0, 1.0, -1.0, 0.3, 0.3, -0.2, 0.8, // w2
    0.0, 0.1, 0.2, -0.1, 0.0, -0.3, // b2
]

func file(_ json: String, _ values: [Float]) -> Data {
    var data = Data("SUNHEAD1".utf8)
    withUnsafeBytes(of: UInt32(json.utf8.count).bigEndian) { data.append(contentsOf: $0) }
    data.append(Data(json.utf8))
    for value in values {
        withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
    }
    return data
}

guard let head = FreepikHead(data: file(json, values)) else { fatalError("the head doesn't parse") }
expect(head.version == "t1", "its version")
expect(head.medium == FreepikHead.LevelRule(fromRung: 3, cut: 0.25, bypassMarqo: 0.9), "Medium's rule")
expect(head.high?.fromRung == 2, "High's rule")
let expected = [0.113_112, 0.167_065_4, 0.349_745_2, 0.040_429_2, 0.149_954_1, 0.179_694_2]
let rungs = head.rungs([1.5, 0.25]) ?? []
expect(rungs.count == 6 && zip(rungs, expected).allSatisfy { abs($0 - $1) < 1e-5 }, "the numbers numpy gives (\(rungs))")
expect(head.rungs([1]) == nil, "features of another size")
expect(head.rungs([.nan, 0]) == nil, "features that aren't numbers")

expect(FreepikHead(data: Data()) == nil, "an empty file")
expect(FreepikHead(data: Data("SUNHEAD1".utf8) + Data([255, 255, 255, 255])) == nil, "a length past the end")
expect(FreepikHead(data: file(json, Array(values.dropLast()))) == nil, "a weight missing")
expect(FreepikHead(data: file(json.replacingOccurrences(of: "0.25,", with: "1.5,"), values)) == nil, "a cut over 1")
expect(FreepikHead(data: file(json.replacingOccurrences(of: "Rung\":3", with: "Rung\":6"), values)) == nil, "no such rung")
expect(FreepikHead(data: file(json.replacingOccurrences(of: "s\":6", with: "s\":5"), values)) == nil, "five outputs")
var zero = values
zero[2] = 0
expect(FreepikHead(data: file(json, zero)) == nil, "a deviation of 0")

let rule = FreepikHead.LevelRule(fromRung: 3, cut: 0.25, bypassMarqo: 0.9)
let neutral = [0.9, 0.04, 0.02, 0.02, 0.01, 0.01]
let explicit = [0.05, 0.05, 0.1, 0.2, 0.2, 0.4]
func says(_ rungs: [Double], _ score: Double, _ marqo: Double) -> FreepikHead.Outcome {
    rule.judge(rungs, score: score, marqo: marqo, digest: 0.6, urgent: 0.9).outcome
}
expect(says(neutral, 0.59, 0.1) == .quiet, "under Concerning there's nothing to drop")
expect(says(neutral, 0.6, 0.1) == .drop, "a flag it disagrees with")
expect(says(explicit, 0.6, 0.1) == .keep, "a flag it agrees with")
expect(says(neutral, 0.95, 0.89) == .drop, "one model at Urgent")
expect(says(neutral, 0.95, 0.9) == .bypass, "both models at Urgent are never dropped")
expect(says(neutral, 0.89, 0.95) == .drop, "Marqo alone at Urgent")
expect(
    rule.judge(neutral, score: 0.7, marqo: 0.2, digest: 0.6, urgent: 0.9).logDescription
        == " head=0.900/0.040/0.020/0.020/0.010/0.010 head-score=0.040 head-cut=0.250 head-says=drop",
    "the log's fields, as Windows writes them"
)

print(failures == 0 ? "FreepikHead tests: all passed" : "FreepikHead tests: \(failures) FAILED")
exit(failures == 0 ? 0 : 1)

// Run by check.sh with Core/Detection/Stage2Rules.swift (Foundation only): screen share's stage 2 rules
// (iOS 1.7.9). It is main.swift so its checks can run at the top level.
import Foundation

var failures = 0
func expect(_ condition: Bool, _ what: String, line: Int = #line) {
    if !condition {
        failures += 1
        print("FAILED (line \(line)): \(what)")
    }
}

// Medium's cut-offs.
func counted(_ score: Double, _ marqo: Double?, floor: Double? = 0.15, both: Bool = true) -> (score: Double, note: String) {
    Stage2Rules.explicit(score, marqo: marqo, floor: floor, urgentNeedsBoth: both, digest: 0.60, urgent: 0.90)
}

// field testing's YouTube Short: Freepik 0.77, Marqo 0.07 on the crop it judged.
let short = counted(0.77, 0.07)
expect(short.score == 0 && short.note == " s2gated=0.77", "Freepik alone under the floor counts for nothing (\(short))")
expect(counted(0.77, 0.15).score == 0.77, "from the floor it counts")
expect(counted(0.77, 0.07, floor: nil).score == 0.77, "with the floor off, as before 1.7.9")
expect(counted(0.77, nil).score == 0.77, "without Marqo, no gate")
expect(counted(0.0, 0.07).note == "", "nothing to gate, nothing logged")

// Urgent needs both, as in Safari: Freepik at Urgent needs Marqo at Concerning.
let lone = counted(0.95, 0.40)
expect(abs(lone.score - 0.89) < 1e-9 && lone.note == " s2urgent=capped", "a lone Urgent stops just under it (\(lone))")
expect(counted(0.95, 0.60).score == 0.95, "Marqo at Concerning: Urgent stands")
expect(counted(0.95, 0.40, both: false).score == 0.95, "with the rule off, as before")
expect(counted(0.95, nil).score == 0.95, "without Marqo, no cap")
expect(counted(0.80, 0.40).score == 0.80, "under Urgent, the rule doesn't apply")

if failures == 0 {
    print("Stage2Rules tests: all passed")
} else {
    print("Stage2Rules tests: \(failures) failed")
    exit(1)
}

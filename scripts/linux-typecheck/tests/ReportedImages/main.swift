// Run by check.sh with Core/Detection/ReportedImages.swift (Foundation only): an image Safari
// reported isn't reported again (iOS 1.7.10, field testing).
import Foundation

var failures = 0
func expect(_ condition: Bool, _ what: String, line: Int = #line) {
    if !condition {
        failures += 1
        print("FAILED (line \(line)): \(what)")
    }
}

let start = Date(timeIntervalSince1970: 1_800_000_000)
let hour: TimeInterval = 3600
var images = ReportedImages()

// field testing: the same picture, twelve hours after its first alert.
images.add("poster", warning: nil, now: start, days: 7)
expect(images.reported("poster", now: start + 12 * hour, days: 7) != nil, "twelve hours later it is still reported")
expect(images.reported("poster", now: start + 7 * 24 * hour, days: 7) == nil, "after 7 days it can be reported again")
expect(images.reported("other", now: start, days: 7) == nil, "another image is new")
expect(images.reported("poster", now: start, days: 0) == nil, "0 days turns it off")

var off = ReportedImages()
off.add("poster", warning: nil, now: start, days: 0)
expect(off.entries.isEmpty, "nothing is kept when it is off")

// The warning shown again is the strongest one it raised.
images.add("urgent", warning: "urgent", now: start, days: 7)
images.add("urgent", warning: nil, now: start + hour, days: 7)
expect(images.reported("urgent", now: start + hour, days: 7)?.warning == "urgent", "a later quieter report keeps Urgent")
images.add("poster", warning: "urgent", now: start + hour, days: 7)
expect(images.reported("poster", now: start + hour, days: 7)?.warning == "urgent", "a later Urgent report raises it")

// Expired entries go, and past the limit the oldest go.
images.add("late", warning: nil, now: start + 8 * 24 * hour, days: 7)
expect(images.entries.count == 1, "expired entries are dropped (\(images.entries.count))")
var full = ReportedImages()
for i in 0...ReportedImages.limit {
    full.add("i\(i)", warning: nil, now: start + Double(i), days: 7)
}
expect(full.entries.count == ReportedImages.limit, "at most \(ReportedImages.limit) are kept")
expect(full.entries["i0"] == nil && full.entries["i\(ReportedImages.limit)"] != nil, "the oldest goes first")

print(failures == 0 ? "ReportedImages tests: all passed" : "ReportedImages tests: \(failures) FAILED")
exit(failures == 0 ? 0 : 1)

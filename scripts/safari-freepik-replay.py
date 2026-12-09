"""Replays Safari's Freepik-decided score under candidate rules, with the two-look rule.
Approximations: a frame's second look is the next frame line of the same size within 15 s
(the log has no video id); an image's second look is `still` (same score); High's cut-offs.
Only the explicit (Freepik) part is replayed; lines decided by the add-on are left out."""
import re, sys
from datetime import datetime
DIG, URG = 0.60, 0.80
rows = []
for l in open(sys.argv[1], errors="replace"):
    if "safari-scored" not in l: continue
    g = lambda k: re.search(k, l)
    mq = g(r"mq=([0-9.]+)/([0-9.]+)"); s2 = g(r"s2=n([0-9.]+)/l([0-9.]+)/m([0-9.]+)/h([0-9.]+)")
    if not mq: continue
    rows.append(dict(t=datetime.fromisoformat(l[:23]), ts=l[5:19], best=float(mq[1]), whole=float(mq[2]),
        fp=(float(s2[3]) + float(s2[4])) if s2 else 0.0, high=float(s2[4]) if s2 else 0.0,
        kind=g(r"kind=(\w+)")[1], size=g(r" (\d+x\d+) ")[1]))

def rule(gate=0.05, both=None, lone_urgent=True, band=None):
    """gate: Marqo whole from which Freepik counts. both: Marqo best crop needed for Urgent (else capped 0.79).
    lone_urgent: a lone urgent look is reported for review. band: (low, P(high)) Freepik counts under the gate
    only with P(high) >= that."""
    def score(r):
        if r["whole"] >= gate: s = r["fp"]
        elif band and r["whole"] >= band[0] and r["high"] >= band[1]: s = r["fp"]
        else: s = 0.0
        if both is not None and s >= URG and r["best"] < both: s = URG - 0.01
        return s
    def settle(i, r):
        s = score(r)
        if s < DIG: return None
        if r["kind"] == "image": nxt = s
        else:
            nxt = next((score(q) for q in rows[i+1:] if q["kind"] == "frame" and q["size"] == r["size"]
                        and (q["t"] - r["t"]).total_seconds() <= 15), 0.0)
        b = min(s, nxt)
        if b >= DIG: return ("confirmed", round(b, 2))
        if s >= URG and lone_urgent: return ("lone urgent", 0.79)
        return None
    out = []
    for i, r in enumerate(rows):
        # a frame that is the second look of a held frame doesn't hold again (approximate)
        res = settle(i, r)
        if res: out.append((r["ts"], r["kind"], r["size"], f"whole {r['whole']:.2f}", f"best {r['best']:.2f}", f"Freepik {r['fp']:.2f}", *res))
    # drop a frame reported as the confirming second look of the one before
    dedup = []
    for o in out:
        if dedup and o[1] == "frame" and dedup[-1][1] == "frame" and dedup[-1][2] == o[2] and dedup[-1][6] == "confirmed": continue
        dedup.append(o)
    return dedup

cands = {
    "1. As run: gate 0.05": rule(),
    "2. Gate 0.15 (tuning only; Windows' gate)": rule(gate=0.15),
    "3. Urgent needs Marqo >= 0.60 (best crop)": rule(both=0.60),
    "4. Gate 0.15 + Urgent needs Marqo >= 0.60": rule(gate=0.15, both=0.60),
    "5. #4, and 0.05-0.15 counts when Freepik P(high) >= 0.90": rule(gate=0.15, both=0.60, band=(0.05, 0.90)),
    "6. Gate 0.05, a lone urgent video frame not reported": rule(lone_urgent=False),
}
for name, out in cands.items():
    print(f"{name}: {len(out)} reports")
    for o in out: print("    ", *o)

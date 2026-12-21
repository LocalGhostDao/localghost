# Security advisories

One page per release that closed a security fault: what was found, which releases have it, what
shipped, and what you have to do. [SECURITY.md](../SECURITY.md) promises this and says how to
report one.

| Advisory | Fixed in | Highest severity | What to do |
|---|---|---|---|
| [LGSA-2026-01](LGSA-2026-01.md) | wisp 0.0.7, 23 October 2026 | medium | upgrade |
| [LGSA-2026-02](LGSA-2026-02.md) | wisp 0.0.8, 13 November 2026 | high | upgrade the box and the app |

Both were published on 21 December 2026, late: the releases' notes said what was fixed on the day,
and the advisories should have come with them. From 0.0.9 on, a cut that closes a fault carries
its advisory.

**How severity is given.** High: someone without your PIN, or without your phone, could get at what
the box holds, or a guard that stands between them and it did not hold. Medium: it takes a foothold
first (a paired phone, one of the box's own daemons taken over, a message you receive), or it
breaks a promise about what is kept or deleted. Low: it needs more than one of those, or little is
lost. No CVSS numbers: one person's guess to a decimal place says less than the sentence beside it.

**Affected releases.** A fault was looked for in the code as it stood when it was found. "0.0.7 and
earlier" means the part it was in is in those releases too; each earlier cut was not tested on
its own.

None of these is known to have been used against anyone.

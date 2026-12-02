# Adversarial review of the recovery layer

The journal recovery layer (PR #45) went through more than twenty rounds of
adversarial review. This document keeps the adjudications that are not code:
the residual boundary the design accepts, and why.

## The accepted residual: verify-then-unlink

POSIX and macOS have no unlink-by-descriptor and no compare-and-delete. Every
deletion by pathname carries an irreducible replace-after-verify race: the
check and the deletion are different system calls, and the entry can be
replaced in between. This applies to the journal's cleanup paths — the swap
capture cleanup and the startup reclamation — wherever they re-verify before
removing.

The window is microseconds wide, and using it requires a sync or backup
adversary that writes into a private 0700 state directory, replacing the entry
or writing in place through an already-open descriptor in exactly that
interval. The mitigations in place:

- capture-by-rename before judging anything,
- content and metadata re-verification of the captured inode,
- restore-to-visible on any mismatch,
- a reclaim stamp riding a dedicated extended attribute, so a foreign
  replacement never verifies,
- post-move re-verification of what was written.

The bytes at risk inside the residual window are redundant copies: the judged
content survives in the write that superseded it or in the retained original.
No userspace design eliminates the residual; never unlinking anything would
trade unbounded disk growth in a user-facing utility for closing a
theoretical window. The boundary is accepted as documented here.

## Smaller adjudications

- **Differential-test drift at `check=`**: the remembered-zoom retry machinery
  re-verifies windows the pre-retry engine abandoned. End-state convergence
  was proven across thirty thousand sequences with symmetric distribution;
  the older baseline predates the retry machinery. Accepted as intended
  behavior drift, final.
- **Equal-mtime precedence conflicts**: surfaced in the partial-restore
  report instead of silently picking the first scan hit — implemented in
  the hardening series.
- **Mutation survivors O2/O3**: adjudicated benign-redundant.

## Cadence of re-review

The recovery layer is re-reviewed adversarially **when it changes
substantively**, not on a calendar: any change to how the journal, the
settings or their evidence is written, merged, quarantined or removed
triggers a review round of the change before it merges. A change that only
reads this machinery, or a change outside it entirely, does not. The reason:
the findings of the hardening series were all borne by the write paths, and
a calendar cadence would review a stable layer while missing the moments the
risk actually moves.

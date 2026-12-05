# LIFTR engineering rules

LIFTR is a personal native SwiftUI watchOS and iOS project. The source repository is public. Keep recordings, health data, credentials, signing files and private analysis/templates out of Git. Use the supplied LIFTR v2 product specification and the current authorized experimental session pilot as product authority.

Use feature branches and pull requests. Keep main buildable. Use one writer for shared package and project files. Separate worker worktrees, disjoint ownership, explicit shared contracts. Do not publish or deploy without user authorization.

The experimental session pilot combines continuous labelled collection with unvalidated causal set/rep proposals. Keep proposals separate from human labels, support unknown reps, and never claim a production classifier or measured accuracy. Never invent real motion recordings, physical-device results or successful builds. Report written, compiled, tested, simulated and physically tested evidence separately.

Preserve stable exercise IDs and recording UUIDs. Raw motion uses Core Motion device coordinates, acceleration in g, rotation rate in rad/s and monotonic seconds since boot. Wall-clock dates use ISO 8601. Schema changes need validator and tests.

Use explicit DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer when the default selection points to CommandLineTools. No global developer-directory or signing changes are necessary.

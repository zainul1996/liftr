# LIFTR

Lift more. Log less.

LIFTR is an offline Apple Watch workout recorder with an iPhone companion. **Version 0.2 is an experimental session pilot:** start one session, keep recording through sets and rest, review possible sets after movement stops, and export the whole session as one ZIP.

Experimental prompts and repetition estimates can be wrong. They are saved separately from your labels. The app does not contain a validated exercise classifier, detect weights, or measure absolute wrist height. Manual set markers, unknown repetition counts and **Other** remain available.

See the [session pilot handoff](docs/session-pilot-handoff.md), [device setup](docs/device-testing.md), [collection guide](docs/data-collection.md), [data schema](docs/data-schema.md), and [privacy notes](docs/privacy.md). The [original Run 1 report](docs/run1-handoff.md) describes the earlier recording build.

## Install on your phone and Watch

You need Git, full Xcode, your own Apple Account in Xcode, and your paired iPhone/Watch. **You do not need GitHub login, Python, Homebrew or XcodeGen just to open the checked-in project and install it.**

```sh
mkdir -p ~/Documents/personal
cd ~/Documents/personal
git clone https://github.com/zainul1996/liftr.git
cd liftr
open LIFTR.xcodeproj
```

Open `LIFTR.xcodeproj`, rather than `Package.swift`. If the editor starts with `import PackageDescription`, you are viewing the Swift package; open the Xcode project above to see the iPhone and Watch app targets.

In Xcode, add your Apple Account under **Settings → Apple Accounts (called Accounts in older Xcode versions)**. Select the blue project entry in the left navigator. Under **Signing & Capabilities**, choose your own team for both `LIFTR` and `LIFTRWatch`. Select scheme `LIFTR`, your physical iPhone, and Run. Then select scheme `LIFTRWatch`, your paired Watch, and Run if it did not install automatically. Follow the trust and Developer Mode prompts. See [the full setup steps](docs/device-testing.md) if a device is unavailable.

A separate macOS user account is optional. You can use an existing account on a family Mac and add your Apple Account only inside Xcode; leave the family member's iCloud account alone.

**Before the gym:** open both apps and complete the short record → label → end → transfer → ZIP export test in the [preflight](docs/device-testing.md#before-every-gym-visit). Free Personal Team provisioning expires after seven days, so check the installed apps before leaving home. [Apple documents these limits](https://developer.apple.com/help/account/basics/about-your-developer-account/).

## Updating an existing clone

```sh
cd ~/Documents/personal/liftr
git status
git pull --ff-only
open LIFTR.xcodeproj
```

If Git reports local changes, preserve them first. Xcode may have saved your team or bundle identifiers in the project. Inspect `git diff`, then keep a private patch or use `git stash push -u -m "Local LIFTR signing settings"` before pulling. Reapply only your signing settings afterward, resolving conflicts carefully. Do not use `git reset --hard`, delete app data, or uninstall the only copy of a recording. Signing settings are local; do not push them.

## What the pilot stores

- One immutable raw motion file per continuous recording, targeting 50 Hz Core Motion updates.
- User acceleration and gravity in g, angular velocity in rad/s, quaternion attitude, and monotonic seconds since boot.
- Session UUID/title, wall-clock dates, timezone, wrist/device/OS, sensor settings and taxonomy snapshot.
- Original manual taps, estimated boundaries, human labels, proposal lifecycle and later corrections as independent events.
- Optional reps and weights; accepting an estimate is distinguishable from entering a counted total.
- SQLite metadata and review state, plus durable journals and deletion markers for recovery.
- WatchConnectivity raw/journal delivery with content-hash conflict checks, retries and acknowledgement only after both match.

The iPhone groups recordings into sessions. It supports rename, per-set review, local deletion and a self-contained ZIP with originals, events, effective labels, diagnostics, manifest and SHA-256 checksums. A partially delivered schema 2 session says **Waiting for session details** and cannot be edited or exported as complete.

All labels are manual or user-confirmed. The exercise library includes the original chest/shoulder presses, three cable fly directions, dumbbell curl, supported triceps extension, leg extension and seated leg curl, plus manual machine lateral raise, pec fly, rear delt, seated row, pulldown and Other. These library entries do not establish automatic recognition support.

## Development and validation

The checked-in project targets iOS 17 and watchOS 10, using Swift 6. Local pilot builds use the Xcode version recorded in the handoff; CI independently compiles with Xcode 26.2 and runs native UI checks with its pinned matching runtime. Device deployment additionally depends on Xcode supporting the actual device OS. Consult [Apple's Xcode compatibility table](https://developer.apple.com/xcode/system-requirements/) if Xcode reports an unsupported device; a newer local build does not by itself require everyone to install the same Xcode version.

For project regeneration and Python validation, install XcodeGen 2.44+ and Python 3.13. Optional Homebrew setup:

```sh
brew install xcodegen python@3.13
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./scripts/bootstrap.sh
./scripts/test.sh
./scripts/build-ios.sh
./scripts/build-watch.sh
```

The scripts use an explicit Xcode path and do not change the Mac's global developer-directory selection or signing credentials. Regeneration reads `project.yml` and can reset generated local signing settings.

Validate an exported session locally:

```sh
python3.13 ml/validation/validate_recording.py /path/to/session.liftr.zip --json
```

The validator checks ZIP paths, CRC, member sizes and hashes, raw schema, sample quality, identities and event/label provenance. It streams motion samples rather than loading a full session's sensor objects. Python uses only its standard library.

Run simulator UI tests with `./scripts/test-ui.sh ios` or `./scripts/test-ui.sh watch`. Their explicit DEBUG/simulator fixtures are synthetic and use isolated storage. Generic device Release builds can check production compilation without signing; they do not validate hardware behavior.

## Privacy and limits

There is no LIFTR backend, login, cloud inference or production training in this build. Raw capture starts only when you start a session. An optional local activity signal can suppress prompts while walking; unavailable activity permission does not prevent manual collection. No heart-rate or location stream is required by the pilot.

The source repository is public. Raw recordings, ZIP exports, journals, photos, health data, private templates, signing files and credentials belong outside Git. Sharing an export uses the destination you choose in the system share sheet.

The experimental engine still needs new-workout evaluation. Simulator checks cannot validate real background capture, haptics, paired delivery, sensor quality or battery use. Keep confirmed manual labels and inspect exports; a plausible estimate is not measured accuracy.

# Build, install and test on your devices

You can use the existing macOS account on the family Mac. A separate macOS user is optional. Add your own Apple Account inside Xcode, and keep the family member's iCloud account unchanged.

## What you need

- Full Xcode with the iOS and watchOS platform components.
- Your own Apple Account added under Xcode **Settings → Apple Accounts (called Accounts in older Xcode versions)**.
- Your paired iPhone and Apple Watch, unlocked and available to Xcode.
- Git to clone or update; the public repository needs no GitHub sign-in.

Python, Homebrew and XcodeGen are development tools, not requirements for opening the checked-in project and installing. The project targets iOS 17/watchOS 10, but Xcode must also support your devices' actual OS versions. If Xcode reports an unsupported OS or missing device component, check [Apple's current compatibility table](https://developer.apple.com/xcode/system-requirements/) before deciding whether Xcode/macOS needs updating. Passing simulator compilation does not establish device compatibility.

## Open the actual app project

```sh
mkdir -p ~/Documents/personal
cd ~/Documents/personal
git clone https://github.com/zainul1996/liftr.git
cd liftr
open LIFTR.xcodeproj
```

For an existing clone, run `git status` before `git pull --ff-only`. Preserve local signing changes as a private patch or named stash first. Never resolve an update by discarding local work or deleting the installed app's only recording copy.

The root `Package.swift` configures shared Swift libraries; it is not the app project. If you see `import PackageDescription` and cannot find the app targets, close that package window and open `LIFTR.xcodeproj` from Finder or the command above. Select the blue project entry in the left navigator to see `LIFTR` and `LIFTRWatch` under Targets.

## Sign and install

1. Add your own Apple Account in Xcode **Settings → Apple Accounts (called Accounts in older Xcode versions)**.
2. For both app targets, choose **Signing & Capabilities → Automatically manage signing**, then your own team. Do not commit local team/provisioning changes.
3. If Xcode requires different bundle identifiers, update the iPhone identifier, its Watch identifier, and `WKCompanionAppBundleIdentifier` consistently. The Watch identifier must be prefixed by the iPhone identifier. Preserve your local changes across updates.
4. Confirm Watch HealthKit plus **Workout processing** and **Audio** background modes are present. Audio mode enables workout haptics; this pilot does not record microphone audio. [Apple's workout-session guidance](https://developer.apple.com/documentation/healthkit/running-workout-sessions) requires it for workout haptic feedback.
5. Connect the iPhone, trust the Mac, and keep the paired Watch nearby and unlocked. Enable Developer Mode on each device when requested. Wait until Xcode's device window shows the device ready: older versions call it **Window → Devices and Simulators**; newer versions use **Manage Devices** or **Xcode → Open Developer Tool → Device Hub**. An icon on the Watch alone does not prove installation succeeded.
6. Select scheme **LIFTR**, choose your physical iPhone, and Run. It embeds the Watch app.
7. Select scheme **LIFTRWatch**, choose the paired physical Watch, and Run explicitly to install and launch the Watch target.
8. Open both apps. Grant requested workout/motion permissions. This pilot is version **0.2**, build **2**.

A free Personal Team profile expires seven days after issuance. Rebuild/reinstall from Xcode when it expires, preserving app data and existing exports. An “app not available” message alone does not diagnose expiry. [Apple account limits](https://developer.apple.com/help/account/basics/about-your-developer-account/), [HealthKit configuration](https://developer.apple.com/documentation/xcode/configuring-healthkit-access), and [device deployment](https://help.apple.com/xcode/mac/current/en.lproj/dev5a825a1ca.html) describe the platform requirements. No agent has validated your current signing profile or physically installed this pilot.

### If Developer Mode or the Watch is missing

The Developer Mode switch may appear only after Xcode starts pairing for development. Initiate pairing/installation in the device window first, then enable Developer Mode in the iPhone and Watch privacy/security settings, restart when asked and confirm after restart. Tap Trust on the Watch only if it actually presents a trust dialog.

Keep the paired iPhone cabled, unlocked and trusted, and the Watch unlocked nearby. Check Xcode's Bluetooth permission under the Mac's Privacy & Security settings. Keep devices on the same nonisolated Wi-Fi network when wireless connectivity is needed. Do not unpair/reset the Watch or sign out of someone else's iCloud account to troubleshoot this setup.

If an old clone has difficult local signing changes, a fresh clone into a different folder is a safe option; keep the old folder and recordings intact.

## Before every gym visit

Complete this short test while the Mac is still available:

1. Open LIFTR on Watch and iPhone. Confirm neither installation is expired or unavailable.
2. Start one session. Mark a short set manually with **Start set → Done**. Enter a known counted total, or deliberately save reps unknown. The session remains active through rest.
3. Mark a second set. Verify exercise context persists and you can still correct it.
4. End the session. If a label is unresolved, save/review it or explicitly leave it unlabelled. Confirm the raw recording saves locally.
5. On iPhone, wait for both raw motion and session details. **Waiting for session details** is not complete delivery. Reopen both apps and Retry if needed.
6. Open the session, inspect labels/sample diagnostics, rename it, and correct one set without changing its original evidence.
7. Use **Export session** and save the one ZIP to Files. Open it on the Mac and optionally validate it with the command below. Keep original app copies until the export is checked.

```sh
python3.13 ml/validation/validate_recording.py /path/to/session.liftr.zip --json
```

Unknown or experimental estimates are acceptable; lost raw data or an incomplete export is not a passing preflight. Do not depend on the pilot for an important gym dataset before this round trip works on your actual paired devices.

## Physical acceptance checks

Record results rather than marking these passed in advance.

| Check | Expected evidence |
| --- | --- |
| Lower wrist and sleep the screen | Exported sample timestamps continue during the active workout |
| Do ordinary rest/walking/phone use | No assumption that all movement is exercise; keep false prompts in original events |
| Continue after a post-set prompt | Cancelled/resumed proposal stays distinct from a confirmed set |
| Use a leg machine | Missing/weak evidence keeps reps unknown; confirmation does not invent a sensor count |
| Phone disconnected during capture | Watch saves locally; after reconnect, same raw+journal pair imports once |
| Restart before the second transfer arrives | Waiting state persists; later matching journal/raw completes it |
| Retry a complete session | UUID and content hashes remain stable; no duplicate visible set |
| Correct labels on phone | Raw SHA stays unchanged; original proposal and corrected human label remain in export |
| Delete a phone session, then retry from Watch | Phone deletion tombstone rejects resurrection; Watch copy remains separate |
| Interrupt or fail storage | Error and recoverable raw/journal evidence; no false successful-save message |
| 60–90 minute workout | Record actual battery, thermal, storage, transfer delay and prompt burden |

Apple's [file-transfer](https://developer.apple.com/documentation/watchconnectivity/wcsession/transferfile(_:metadata:)) and [user-info](https://developer.apple.com/documentation/watchconnectivity/wcsession/transferuserinfo(_:)) APIs require physical paired-device verification. Simulator UI tests exercise synthetic flow and deterministic pairing logic, not real WatchConnectivity delivery, permissions or battery behavior.

## Optional developer commands

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./scripts/test.sh
./scripts/build-ios.sh
./scripts/build-watch.sh
```

These simulator builds disable signing. `project.yml` is the generation source; `xcodegen generate` can reset generated local team values. Reapply your signing settings carefully. No script signs, uploads, deploys or publishes the app.

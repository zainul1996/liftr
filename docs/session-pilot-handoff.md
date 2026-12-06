# Session pilot handoff — version 0.2, build 2

This revision records a whole workout and adds experimental causal set/rep proposals. It preserves manual labels, unknown counts, original predictions and raw motion, and prepares one self-contained session ZIP on iPhone. It is ready for the physical preflight only after the linked branch checks pass; it is not a production classifier or a physically validated release.

## What changed

- Watch **Start Session** keeps raw capture active across rest. Manual **Start set → Done** remains available.
- A bounded causal processing pipeline proposes possible sets after inactivity. Confirmation, rejection, continuation and cancellation remain separate events. Saved manual intervals suppress duplicate late review without changing detector evidence.
- Reps can be entered, explicitly accepted from an estimate, or unknown. Exercise choices carry their independent/context/manual provenance. Leg suggestions use context and can abstain from a count.
- Session metadata captures UUID/title, timezone, wall-clock/monotonic anchors, device/sensor configuration, taxonomy and detector versions.
- iPhone lists sessions, renames them, reviews individual labels with originals/history, deletes its own copy and exports one ZIP.
- Raw files remain immutable. SQLite plus append-only event journals and durable tombstones support recovery, explicit conflict detection and deleted-copy retry rejection.
- Schema 2 raw and journal can arrive in either order. A raw-only session waits for details; ACK/export requires the matched committed pair. Schema 1 migration remains supported. Historical whole-second event dates replay idempotently alongside canonical milliseconds without rewriting original bytes or accepting a distinct-millisecond payload under the same event UUID.
- Standard ZIP STORE streams originals, events, effective labels and quality metadata with CRC/SHA inventory, capped at 2 GiB. Python independently validates the resulting archive.

Key files are `apps/watch`, `apps/ios`, `packages/LIFTRCore`, `packages/LIFTRMotion`, `packages/LIFTRPersistence`, `packages/LIFTRSync`, `ml/validation`, `tests`, `project.yml`, and `scripts/test-ui.sh`. The project stays native SwiftUI with no backend or new third-party runtime dependency.

## Evidence and its limits

Local builds use Xcode **27.2 (27B52)** and Swift **6.4.2** through an explicit `DEVELOPER_DIR`; no global toolchain or signing settings were changed. CI separately checks its pinned Xcode versions. The [current pull request](https://github.com/zainul1996/liftr/pull/3) and [Actions runs](https://github.com/zainul1996/liftr/actions) are the live check authority; historical Run 1 results are not substituted for this revision.

| Level | Pilot evidence |
| --- | --- |
| Shared logic | 71 Swift tests: 45 Core/persistence and 26 Motion tests, including 19 new session-persistence cases |
| Python | 23 standard-library tests, including schema 1/2, streamed validation, unsafe/corrupt ZIPs, identity/provenance and checksum failures |
| Cross-language export | Native Swift session ZIP read by Python `zipfile`; CRC, member hashes and validator pass |
| Native UI | Phone and compact Watch primary flows pass. All 11 distinct phone cases pass across runs; complete-suite current outcomes are recorded in PR #3/check runs |
| Device-SDK compilation | Unsigned generic iOS and watchOS Release builds; no signing/install claim |
| Physical devices | Not tested by the agents: permissions, background capture, actual sensor rate, haptics, paired delivery, interruptions and battery |
| Gym performance | No new-workout recognition accuracy or rep-error result; no production model trained |

The actual synthetic phone review/export smoke test preserves original samples, labels and boundary provenance while adding human corrections. Its raw metadata remains `unreviewed`, intentionally: per-set confirmation/correction provenance is authoritative for reviewed labels. The validator warning about original raw review status does not make every confirmed set unreviewed or make unlabelled session time ground truth.

### Long-session Mac diagnostic

The optional `liftr-session-benchmark` generates synthetic samples; no private recording is compiled into the app or repository. On this Mac, 270,001 samples represent 90 minutes at 50 Hz and produce about 57 MB raw plus a 57 MB ZIP. Optimized import takes about 4.2 seconds, 100 annotation writes about 0.5 seconds, export about 0.4 seconds, and the returned preview has 264 points.

Fresh-process peak resident memory is about 15 MB for 15,001 samples versus 17 MB for 270,001 after adding explicit autorelease scopes. These measurements cover generation/import/export on a Mac, not Watch memory, battery or real sensor behavior. They demonstrate the tested workload rather than an unlimited capacity guarantee.

Reproduce locally:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift build -c release --product liftr-session-benchmark
LIFTR_BENCHMARK_BIN="$(swift build -c release --show-bin-path)"
/usr/bin/time -l "$LIFTR_BENCHMARK_BIN/liftr-session-benchmark" .build/synthetic-benchmark
```

The output includes a JSON timing/size report. All generated values and labels are explicitly synthetic. Tests and export do not depend on this optional benchmark.

## Known limitations

`causal-phase-pilot-1` is a new causal engineering baseline with synthetic tests. It is not the previously explored offline methods copied into a Watch model, and no measured accuracy is assigned to it. Peak/cycle evidence, set boundaries and exercise identity are separate uncertainties.

Unknown/denied activity context does not block manual recording and may permit walk-stop false prompts. A high-confidence walking veto can conservatively miss a real set if walking immediately follows it. Gaps/backpressure invalidate automatic count continuity while raw capture continues. Heart rate and relative altitude are not collected by this pilot.

A short pause inside five-plus-five can be one continuing set or two bouts; the detector cannot infer the user's intended convention reliably. Weak leg signals can resemble quiet grip, breathing, bracing or handling. Do not treat periodicity as validated leg recognition. Exact gym entry/exit, automatic weight detection and recognition of all library exercises remain unsupported.

Phone deletion does not delete the Watch copy or externally saved exports. Tombstones prevent the phone copy returning on retry. A corrupt-index recovery folder can retain private historical data and needs deliberate retention. Long workouts and transfer interruptions must be checked physically.

## Build and install on this Mac

The repository already contains `LIFTR.xcodeproj`; open that project in Xcode. Do not open `Package.swift` as the app project. Use your own Apple Account in Xcode and choose your own signing team for **both** app targets. Run **LIFTR** on the iPhone, then **LIFTRWatch** on its paired Watch. No agent signs or installs this build for you.

Follow the [device guide](device-testing.md) for Developer Mode, trust/pairing, device-window names and local signing edits. A separate macOS account is optional. GitHub sign-in, Python, Homebrew and XcodeGen are unnecessary for opening the checked-in project. If an older clone has local signing changes, preserve it and use a fresh folder rather than discarding work.

Before the gym, complete [record → label → end → paired transfer → one ZIP export](device-testing.md#before-every-gym-visit). Free Personal Team provisioning expires after seven days, so open the installed apps before leaving home. Xcode also needs to support each device's actual OS; compilation alone does not prove that pairing/deployment is ready.

## Next collection and next run

Use the pilot on new visits only after the physical preflight passes. Keep counted reps separate from accepted estimates, correct exercise identity, record machine variants and uncertainty, and preserve false/missed prompts in the journal. Collect natural rest/transitions and matched seated-handle controls as well as exercise; retain session UUIDs for held-out splits.

The next engineering run should inspect exported real sessions for data loss, prompt burden, false/missed sets, count error, background continuity and battery. Only then choose/refine the causal thresholds or train/evaluate a model. This handoff does not start training, deploy a release or claim independent gym validation.

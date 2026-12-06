# Recording and session formats

The Swift source of truth is `packages/LIFTRCore/Sources/Models.swift` and `SessionModels.swift`. Schema 1 remains readable. New pilot recordings use schema 2, taxonomy 2 and optional session/event fields; unknown future schemas are rejected.

## Immutable raw file

`<recording-UUID>.liftr.json` contains `metadata`, `samples` and original `annotations`. Raw samples are written incrementally and never rewritten by phone review. Optional Swift fields may be absent rather than null.

Every sample has monotonic `timestamp` (seconds since Watch boot), `userAcceleration` and `gravity` (`x,y,z` in g), `rotationRate` (`x,y,z` in rad/s), and attitude quaternion (`x,y,z,w`). The coordinate-frame string is `CMDeviceMotion device axes, xArbitraryZVertical reference frame`; target rate starts at 50 Hz. Actual rate and gaps come from timestamps. These quantities do not measure absolute wrist height, body-relative position or weight.

Metadata retains recording/session UUIDs, app-generated participant pseudonym, wall-clock start/end, wrist/model/OS, sensor configuration, schema/taxonomy versions, review status, mode and interruption status. ISO 8601 encoding preserves milliseconds; the decoder also accepts old whole-second dates. Monotonic timestamps remain the alignment authority within a recording; clocks from different boots are not interchangeable.

Schema 2 adds `sessionInfo`: optional title, timezone, wall-clock/monotonic anchors, app/detector versions, numeric detector configuration, taxonomy snapshot, optional crown orientation and sensor availability, experimental-pilot flag and explicit synthetic marker. A custom stable exercise ID must exist in the recorded snapshot or current library. A file with an unknown future schema is not accepted as a generic fallback.

## Human annotations

A `SetAnnotation` has a stable UUID, exercise ID, sample-aligned start/end, optional reps, weight, machine variant, optional rep boundaries and optional provenance:

- `boundarySource`: `manualTap`, `estimatedConfirmed`, `manualCorrection` or `legacyUnknown`.
- `startTapTimestamp` / `endTapTimestamp`: original exact tap times, separate from sample-aligned bounds.
- `repCountSource`: `humanEntered`, `acceptedEstimate` or `unknown`. Missing means legacy/unspecified provenance.
- `confirmedAt` and `proposalID` when applicable.

Unknown reps are absent/null, never a fabricated integer. A user accepting an estimate does not turn it into independently counted ground truth. Set totals do not imply per-rep timestamps. Labels must not overlap, and effective intervals must fit the actual retained raw timeline. Raw samples outside explicit intervals remain unlabelled context.

Phone corrections contain the full new label snapshot. `actualReps: null` and `weightKG: null` mean cleared/unknown, not unchanged. Editing labels preserves original timing provenance unless boundaries are explicitly changed. Recording-level legacy reviews apply only to legacy individual sets, never to every set in a continuous recording.

## Independent append-only evidence

A `SessionEvent` includes event/recording/session UUIDs, wall-clock creation date, optional Watch monotonic timestamp, origin, kind and optional annotation/proposal/context/title/note. Phone-origin events never use phone uptime as though it were Watch time.

Events retain session start/end, manual taps, proposal creation, explicit confirmation/rejection, cancellation/continuation, exercise-context changes, renames and annotation corrections. `relatedProposalID` links cancellation/continuation to the original proposal. Continued, cancelled, rejected or already confirmed candidates cannot later be confirmed as fresh unanswered sets.

An `ExperimentalProposal` stores estimated boundaries, optional estimated reps, candidate IDs, method version, evidence, low-motion status and `candidateProvenance` (`independent`, `confirmedContext`, `manualContext`, `unknown`). Context-derived exercise choices are not sensor classifier predictions. Predictions never become human labels without a separate confirmation event.

The app stores complete fsynced event lines in `<UUID>.events.jsonl` and structured copies in SQLite. Completed lines recover idempotently after a crash. A torn final line is retained separately before new lines are appended. UUID collisions with different payloads are errors. Interrupted annotations outside recovered raw bounds stay in the original evidence but are excluded from effective labels.

## Delivery pair and readiness

Final raw and a `SessionJournal` snapshot transfer separately. The journal contains schema 2 metadata, original events and the final raw SHA-256. Either arrival order survives relaunch. The receiver validates every raw sample with a bounded parser, verifies metadata/identity/hash agreement and commits every event before marking the journal digest complete.

A raw-only session shows **Waiting for session details**. A prepared journal file without a committed/recovered event digest is not complete. The iPhone acknowledges a schema 2 recording only after raw and matching journal are durable. A stale snapshot digest cannot acknowledge newer details. Schema 1 retains its raw-only delivery behavior.

Snapshots sent through WatchConnectivity have immutable digest-based filenames, so a retry cannot change an already queued file. Explicit local deletion retains durable recording/session tombstones outside the rebuildable SQLite index. A deleted iPhone copy cannot be resurrected by a delayed Watch retry; the Watch receives a deletion receipt and keeps its own copy locally.

## One session ZIP

`<session-UUID>.liftr.zip` uses standard ZIP STORE, UTF-8 paths, CRC-32 and streamed writes. Native Foundation/CryptoKit plus the standard ZIP layout avoid a new runtime dependency. Archives are limited to **2 GiB total and 65,535 members**; ZIP64 and compression are not emitted.

Each recording folder contains unchanged raw JSON, received journal, current event array, original JSONL when present, original annotations, effective annotations, sensor metadata, sampling-quality summary and legacy review history. The root `manifest.json` records stable identities, file paths, sizes and SHA-256 hashes. `checksums.sha256` covers every payload and the manifest; it excludes itself to avoid a recursive digest. File paths use UUIDs rather than user-entered titles.

Export runs on the persistence actor, streams large files, and atomically replaces a disposable cached ZIP only after completion. A failed retry preserves the previous good export and all originals. Deleting a session removes its app-owned ZIP cache; user-saved Files copies remain separate.

## Validate locally

```sh
python3.13 ml/validation/validate_recording.py /path/to/session.liftr.zip --json
python3.13 ml/validation/validate_recording.py /path/to/recording.liftr.json --json
python3.13 -m unittest discover -s tests/python -v
```

The standard-library validator checks safe/unique ZIP paths, CRC, exact inventory, sizes/hashes, raw schema/units/finite samples/monotonic time, recorded taxonomy, identities, original-evidence preservation, effective annotation replay and provenance. Motion objects are decoded one at a time; only timing scalars are retained for exact interval diagnostics. Directory validation selects `*.liftr.json` and `*.liftr.zip`, excluding journals and databases. Exit codes are 0 valid, 1 invalid, 2 invalid CLI usage.

The raw file's `labelReviewStatus` is immutable and may remain `unreviewed` after individual sets are confirmed. Training/evaluation adapters must inspect effective per-set events and `repCountSource`, not discard every labelled set because of the original session-level flag. Unlabelled rest/transitions remain context. Accepted estimates are not independent rep-error labels.

Schema acceptance does not validate exercise truth, estimate accuracy or a rep count. Synthetic fixtures explicitly say `synthetic` and must never enter a production dataset.

## Storage recovery

SQLite stores metadata, events, reviews, delivery state and migration markers separately from raw files. Legacy JSON reviews/ACKs migrate transactionally and are removed only after commit. Review submission order is independent of wall-clock changes.

Raw/session deletion stages files inside the SQLite transaction and restores them on failure. Durable tombstones protect against retry and index-rebuild resurrection. Corrupt SQLite is preserved with journal companions in a private `Index-Recovery-<UUID>` folder before rebuilding raw metadata and replaying durable event journals. Such recovery copies may contain historical review data and require deliberate retention. Ordinary locks/storage failures and unsupported future database versions do not trigger index reset.

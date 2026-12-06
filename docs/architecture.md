# Session pilot architecture

The Watch owns continuous raw capture and the workout lifecycle. The phone owns session review and export. Both use native SwiftUI, shared Codable models, SQLite structured state and separate immutable raw files. There is no backend or production ML model.

## Data path

1. Start an `HKWorkoutSession` and register the recording/session identity.
2. Collect Core Motion device-motion samples on a serial queue. Accept finite ordered samples, stream them to disk, and pass accepted samples to a bounded causal experimental pipeline.
3. Keep exact manual taps and algorithm proposals in the durable append-only event journal. Human labels and accepted estimates retain distinct provenance.
4. After inactivity, present a possible set. Exercise context can narrow manual choices without pretending to classify the sensor signal. Continued/rejected/cancelled candidates remain evidence.
5. End/finalize the raw file, retain unresolved/unlabelled context, and create the final hashed journal snapshot.
6. Queue raw and immutable journal snapshots. The phone stages temporary WatchConnectivity URLs synchronously, validates/imports off the main actor, and acknowledges only the durable matching pair.
7. Review via bounded cached previews and structured annotations/events. Export one streaming session ZIP with originals and effective labels.

## Package boundaries

- `LIFTRCore`: domain, taxonomy, versioned session/evidence contracts and label reducer.
- `LIFTRMotion`: streaming raw writer, capture lifetime guards, quality and experimental causal processing.
- `LIFTRPersistence`: bounded parser, SQLite, append-only event durability, tombstones, pairing, preview cache, ZIP/CRC/SHA export.
- `LIFTRSync`: activated WatchConnectivity file/user-info delivery, digest acknowledgements and retry.
- `apps/watch` / `apps/ios`: platform UI and lifecycle adapters.
- `ml/validation`: standard-library raw/session ZIP validation; no training in this pilot.

## Reliability decisions

Raw JSON is immutable after finalization. Corrections are complete independent label snapshots. Event UUID collisions and raw payload conflicts are errors rather than silent overwrites. File/journal acknowledgement means both parts were verified and committed, not merely that a system transfer callback fired. Stable tombstones survive index rebuilding.

Long recordings never require a full raw sample array for import, list/detail, corrections or ZIP export. The parser buffers one sample and a capped waveform, the store caches up to eight previews, and hashing/ZIP copying use fixed chunks. Explicit autorelease scopes prevent Cocoa temporary read buffers accumulating through a long loop. The optional optimized synthetic benchmark measures the Mac implementation; it is not a Watch battery or hardware guarantee.

ZIP STORE reuses the standard format with native file I/O and CryptoKit; Python `zipfile` independently verifies CRC and hashes. Compression and ZIP64 add no necessary pilot value, so the implementation enforces its 2 GiB/65,535-member limit. SwiftUI navigation, native UIKit sharing and Apple sensor/workout frameworks avoid external runtime libraries.

## Validation boundaries

Causal processing cannot use whole-clip PCA, centered smoothing, future samples or hard-coded expected rep counts. Physical motion, interrupted capture, haptics, paired transfers and battery remain device gates. Synthetic tests can check state, event provenance and failure recovery, but cannot establish detection accuracy.

Official platform references: [Core Motion](https://developer.apple.com/documentation/coremotion/cmmotionmanager), [workout background/haptics](https://developer.apple.com/documentation/healthkit/running-workout-sessions), [file transfer](https://developer.apple.com/documentation/watchconnectivity/wcsession/transferfile(_:metadata:)), [native sharing](https://developer.apple.com/documentation/uikit/uiactivityviewcontroller).

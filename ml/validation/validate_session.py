"""Validate native STORE ZIP, hashes, raw schemas, original events and effective labels."""
from __future__ import annotations
import hashlib
import io
import json
import math
from pathlib import Path, PurePosixPath
from uuid import UUID
import zipfile


def validate_session_zip(path: Path):
    from validate_recording import ValidationReport, unique_object, EXERCISES
    from streaming_recording import validate_stream
    report = ValidationReport()
    try:
        with zipfile.ZipFile(path) as archive:
            infos = archive.infolist()
            names = [i.filename for i in infos]
            if len(names) != len(set(names)) or len(names) > 65535:
                raise ValueError("duplicate or excessive ZIP members")
            for info in infos:
                p = PurePosixPath(info.filename)
                if p.is_absolute() or ".." in p.parts or "\\" in info.filename or info.is_dir() or "\0" in info.filename:
                    raise ValueError("unsafe ZIP member path")
                if info.compress_type != zipfile.ZIP_STORED or info.file_size > 2_147_483_648:
                    raise ValueError("expected bounded uncompressed STORE members")
                if info.external_attr >> 16 & 0o170000 == 0o120000:
                    raise ValueError("symlink member prohibited")
            if sum(i.file_size for i in infos) > 2_147_483_648:
                raise ValueError("session exceeds 2 GiB ZIP limit")

            def small(name):
                with archive.open(name) as source:
                    data = source.read(16_777_217)
                if len(data) > 16_777_216:
                    raise ValueError("structured member exceeds 16 MiB")
                return json.loads(data, object_pairs_hook=unique_object)

            manifest = small("manifest.json")
            if manifest.get("format") != "liftr-session" or manifest.get("schemaVersion") != 2:
                raise ValueError("unsupported session manifest")
            session_id = str(UUID(manifest["sessionID"]))
            if type(manifest.get("synthetic")) is not bool:
                raise ValueError("manifest must declare synthetic provenance")
            expected = {}
            for member in manifest["files"]:
                name = member["path"]
                if name in expected or name in ("manifest.json", "checksums.sha256"):
                    raise ValueError("duplicate or recursive manifest member")
                expected[name] = member
            if set(names) != set(expected) | {"manifest.json", "checksums.sha256"}:
                raise ValueError("ZIP members do not match manifest")
            checksums = {}
            with archive.open("checksums.sha256") as source:
                checksum_bytes=source.read(16_777_217)
            if len(checksum_bytes)>16_777_216:
                raise ValueError("checksum list exceeds structured member limit")
            for line in checksum_bytes.decode("utf-8").splitlines():
                digest, name = line.split("  ", 1)
                if name in checksums:
                    raise ValueError("duplicate checksum name")
                checksums[name] = digest
            if set(checksums) != set(expected) | {"manifest.json"}:
                raise ValueError("checksums must cover payloads and manifest")
            for name, digest in checksums.items():
                hasher, size = hashlib.sha256(), 0
                with archive.open(name) as source:
                    while chunk := source.read(1_048_576):
                        hasher.update(chunk)
                        size += len(chunk)
                if hasher.hexdigest() != digest:
                    raise ValueError("checksum mismatch: " + name)
                if name in expected and (expected[name]["sha256"] != digest or expected[name]["size"] != size):
                    raise ValueError("manifest size/hash mismatch: " + name)
            recording_ids = set()
            for record in manifest["recordings"]:
                identity = str(UUID(record["id"]))
                if identity in recording_ids:
                    raise ValueError("duplicate recording identity")
                recording_ids.add(identity)
                raw_name = record["rawPath"]
                if expected[raw_name]["sha256"] != record["rawSHA256"]:
                    raise ValueError("raw hash identity mismatch")
                context = {}
                with archive.open(raw_name) as source:
                    raw_report = validate_stream(io.TextIOWrapper(source, encoding="utf-8"), context)
                report.errors.extend(f"{identity}: {e}" for e in raw_report.errors)
                report.warnings.extend(f"{identity}: {w}" for w in raw_report.warnings)
                report.sample_count += raw_report.sample_count
                if raw_report.sample_count != record["sampleCount"]:
                    raise ValueError("sample count does not match raw")
                metadata = small(record["metadataPath"])
                if _semantic(metadata) != _semantic(context["metadata"]):
                    raise ValueError("metadata sidecar differs from immutable raw")
                if str(UUID(metadata["id"])) != identity or str(UUID(metadata["sessionID"])) != session_id:
                    raise ValueError("recording/session identity mismatch")
                originals = small(record["originalAnnotationsPath"])
                if _semantic(originals) != _semantic(context["annotations"]):
                    raise ValueError("original annotations differ from immutable raw")
                effective = small(record["effectiveAnnotationsPath"])
                events = small(record["eventsPath"])
                known = set(EXERCISES) | {e["id"] for e in metadata.get("sessionInfo", {}).get("taxonomySnapshot", [])}
                _validate_events(events, identity, session_id, known, originals)
                _validate_annotations(effective, known)
                first, last = context["first_timestamp"], context["last_timestamp"]
                if any(a["startTimestamp"] < first - .001 or a["endTimestamp"] > last + .001 for a in effective):
                    raise ValueError("effective annotation is outside immutable raw timeline")
                reviews = small(record["reviewsPath"])
                replay = _effective_annotations(originals, events, reviews, metadata, first, last)
                if _without_nulls(replay) != _without_nulls(effective):
                    raise ValueError("effective annotations do not match original human evidence and corrections")
                if record["schemaVersion"] == 2:
                    journal = small(record["journalPath"])
                    if journal.get("schemaVersion") != 2 or _semantic(journal["metadata"]) != _semantic(metadata) or journal["rawSHA256"] != record["rawSHA256"]:
                        raise ValueError("raw and journal pair do not match")
                    _validate_events(journal["events"], identity, session_id, known, originals)
                    by_id = {e["id"]: e for e in events}
                    if any(_semantic(by_id.get(e["id"])) != _semantic(e) for e in journal["events"]):
                        raise ValueError("received journal evidence missing or changed in current events")
                elif record["schemaVersion"] != 1:
                    raise ValueError("unknown raw schema")
            if not recording_ids:
                raise ValueError("empty session")
    except (OSError, ValueError, KeyError, TypeError, zipfile.BadZipFile, RuntimeError) as exc:
        report.errors.append("session: " + str(exc))
    return report


def _validate_annotations(items, known):
    if not isinstance(items, list):
        raise ValueError("annotations must be an array")
    ids, end = set(), None
    for a in sorted(items, key=lambda x: x["startTimestamp"]):
        identity = str(UUID(a["id"]))
        start, stop = a["startTimestamp"], a["endTimestamp"]
        if identity in ids or a["exerciseID"] not in known or not _finite(start) or not _finite(stop) or start < 0 or stop <= start:
            raise ValueError("invalid annotation identity/timeline")
        ids.add(identity)
        if end is not None and start < end:
            raise ValueError("overlapping effective annotations")
        end = stop
        reps, weight = a.get("actualReps"), a.get("weightKG")
        if reps is not None and (type(reps) is not int or reps < 0):
            raise ValueError("invalid human rep label")
        if weight is not None and (not _finite(weight) or weight < 0):
            raise ValueError("invalid human weight label")
        if a.get("repCountSource") not in (None, "humanEntered", "acceptedEstimate", "unknown"):
            raise ValueError("invalid count provenance")


def _finite(value):
    return type(value) in (int, float) and math.isfinite(value)


def _validate_events(events, recording_id, session_id, known, originals):
    from datetime import datetime
    if not isinstance(events, list):
        raise ValueError("events must be array")
    ids, proposals = set(), set()
    annotation_ids = {a["id"] for a in originals}
    kinds = {"sessionStarted", "manualSetStarted", "manualSetEnded", "proposalCreated", "proposalConfirmed", "proposalRejected", "annotationCorrected", "exerciseContextChanged", "sessionEnded", "sessionRenamed", "proposalCancelled", "proposalContinued", "note"}
    for e in events:
        identity = str(UUID(e["id"]))
        if identity in ids or str(UUID(e["recordingID"])) != recording_id or str(UUID(e["sessionID"])) != session_id or e["kind"] not in kinds:
            raise ValueError("event identity/kind mismatch")
        ids.add(identity)
        created = datetime.fromisoformat(e["createdAt"].replace("Z", "+00:00"))
        if created.tzinfo is None or not isinstance(e.get("origin"), str):
            raise ValueError("event requires date/origin provenance")
        if e.get("monotonicTimestamp") is not None and not _finite(e["monotonicTimestamp"]):
            raise ValueError("invalid event monotonic time")
        proposal = e.get("proposal")
        if proposal is not None:
            if not _finite(proposal["startTimestamp"]) or not _finite(proposal["endTimestamp"]) or proposal["endTimestamp"] <= proposal["startTimestamp"]:
                raise ValueError("invalid proposal timeline")
            if not set(proposal["candidateExerciseIDs"]) <= known:
                raise ValueError("unknown proposal candidate ID")
            if proposal.get("candidateProvenance") not in (None, "independent", "confirmedContext", "manualContext", "unknown"):
                raise ValueError("unknown candidate provenance")
            if e["kind"] == "proposalCreated":
                proposals.add(proposal["id"])
        if e["kind"] in ("proposalCancelled", "proposalContinued") and e.get("relatedProposalID") not in proposals:
            raise ValueError("proposal lifecycle has no original proposal")
        annotation = e.get("annotation")
        if e["kind"] in {"manualSetEnded", "proposalConfirmed", "annotationCorrected"}:
            if annotation is None:
                raise ValueError("human label event missing annotation")
            _validate_annotations([annotation], known)
            if e["kind"] == "annotationCorrected" and annotation["id"] not in annotation_ids:
                raise ValueError("correction has no original target")
            if e["kind"] == "proposalConfirmed" and annotation.get("proposalID") not in proposals:
                raise ValueError("confirmation has no original proposal")
            annotation_ids.add(annotation["id"])


def _without_nulls(value):
    if isinstance(value, dict):
        return {k: _without_nulls(v) for k, v in value.items() if v is not None}
    if isinstance(value, list):
        return [_without_nulls(v) for v in value]
    return value


def _effective_annotations(originals, events, reviews, metadata, first, last):
    import copy
    from validate_recording import EXERCISES
    items = copy.deepcopy(originals)
    if metadata["schemaVersion"] == 1 and metadata["mode"] == "set" and len(items) == 1:
        items[0].setdefault("equipment", metadata.get("equipment"))
    if metadata["mode"] == "set" and reviews:
        review = reviews[-1]
        if not items and last > first:
            items = [{"id": metadata["id"], "exerciseID": review["exerciseID"], "startTimestamp": first,
                      "endTimestamp": last, "actualReps": review.get("actualReps"),
                      "weightKG": review.get("weightKG"), "boundarySource": "legacyUnknown"}]
        elif len(items) == 1:
            # Legacy equipment changes were UI-derived; effective metadata remains independently checked.
            for key in ("exerciseID", "actualReps", "weightKG"):
                items[0][key] = review.get(key)
    by_id = {a["id"]: a for a in items}
    for e in events:
        if e["kind"] in ("manualSetEnded", "proposalConfirmed", "annotationCorrected"):
            by_id[e["annotation"]["id"]] = e["annotation"]
    return sorted((a for a in by_id.values() if first-.001 <= a["startTimestamp"] and a["endTimestamp"] <= last+.001),
                  key=lambda a: a["startTimestamp"])


def _semantic(value, key=None):
    """Known ISO dates compare at schema millisecond precision; original bytes stay untouched."""
    from datetime import datetime
    if isinstance(value, dict):
        return {k: _semantic(v, k) for k, v in value.items() if v is not None}
    if isinstance(value, list):
        return [_semantic(v) for v in value]
    if key in {"startedAt", "endedAt", "createdAt", "confirmedAt", "reviewedAt"} and isinstance(value, str):
        return round(datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()*1000)
    return value

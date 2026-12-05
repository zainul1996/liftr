"""All data are synthetic. Tests exercise semantic validation beyond merely reading a ZIP."""
import copy
import hashlib
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "ml" / "validation"))
from validate_recording import validate_recording, validate_file
from test_validation import synthetic_recording


def schema2():
    r = synthetic_recording()
    m = r["metadata"]
    m.update(schemaVersion=2, taxonomyVersion=2, mode="continuous")
    m.pop("exerciseID");m.pop("actualReps");m.pop("weightKG")
    m["sessionInfo"] = {"title": "Synthetic session", "timeZoneIdentifier": "UTC", "appVersion": "0.2.0",
                        "synthetic": True, "pilotEnabled": True,
                        "startedMonotonicTimestamp": 100.0, "endedMonotonicTimestamp": 102.0,
                        "taxonomySnapshot": [{"id": "machine_chest_press", "name": "Synthetic press",
                                              "equipment": "Synthetic machine", "capability": "manual"}]}
    r["annotations"] = []
    return r


def payload(r=None):
    r = r or schema2()
    m = r["metadata"]
    a = {"id": "22222222-2222-4222-8222-222222222222", "exerciseID": "machine_chest_press",
         "startTimestamp": 100.1, "endTimestamp": 101.9, "boundarySource": "manualTap",
         "startTapTimestamp": 100.09, "endTapTimestamp": 101.91, "repCountSource": "unknown"}
    e = {"id": "33333333-3333-4333-8333-333333333333", "recordingID": m["id"], "sessionID": m["sessionID"],
         "kind": "manualSetEnded", "createdAt": m["endedAt"], "origin": "synthetic-test", "annotation": a}
    encode = lambda x: json.dumps(x, sort_keys=True, separators=(",", ":")).encode()
    raw = encode(r)
    files = {"original.liftr.json": raw, "metadata.json": encode(m), "original.json": encode(r["annotations"]),
             "effective.json": encode([a]), "events.json": encode([e]), "reviews.json": encode([]),
             "journal.json": encode({"schemaVersion": 2, "metadata": m, "events": [e], "rawSHA256": hashlib.sha256(raw).hexdigest()})}
    record = {"id": m["id"], "schemaVersion": m["schemaVersion"], "rawPath": "original.liftr.json",
              "metadataPath": "metadata.json", "originalAnnotationsPath": "original.json", "effectiveAnnotationsPath": "effective.json",
              "eventsPath": "events.json", "reviewsPath": "reviews.json", "journalPath": "journal.json",
              "rawSHA256": hashlib.sha256(raw).hexdigest(), "sampleCount": len(r["samples"])}
    return files, record, m["sessionID"]


def archive(path, files, record, session_id, *, corrupt_checksum=False, extra=False):
    manifest = {"format": "liftr-session", "schemaVersion": 2, "sessionID": session_id, "synthetic": True,
                "recordings": [record], "files": [{"path": n, "size": len(b), "sha256": hashlib.sha256(b).hexdigest()}
                                                   for n, b in files.items()]}
    contents = dict(files)
    contents["manifest.json"] = json.dumps(manifest).encode()
    sums = {name: hashlib.sha256(data).hexdigest() for name, data in contents.items()}
    if corrupt_checksum:
        sums["events.json"] = "0" * 64
    contents["checksums.sha256"] = "".join(f"{digest}  {name}\n" for name, digest in sums.items()).encode()
    with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_STORED) as z:
        for name, data in contents.items():
            z.writestr(name, data)
        if extra:
            z.writestr("../unexpected", b"synthetic")


class SessionValidationTests(unittest.TestCase):
    def test_schema2_unknown_reps_and_optional_provenance(self):
        r = schema2()
        self.assertTrue(validate_recording(r).valid)
        r["annotations"] = [{"id": "22222222-2222-4222-8222-222222222222", "exerciseID": "machine_chest_press",
                             "startTimestamp": 100.1, "endTimestamp": 101.9,
                             "boundarySource": "estimatedConfirmed", "repCountSource": "acceptedEstimate"}]
        self.assertTrue(validate_recording(r).valid)
        r["annotations"][0]["repCountSource"] = "fabricated"
        self.assertFalse(validate_recording(r).valid)

    def test_schema2_snapshot_required_and_custom_id_supported(self):
        r = schema2();r["metadata"]["sessionInfo"]["taxonomySnapshot"][0]["id"] = "custom_machine"
        r["metadata"]["exerciseID"] = "custom_machine"
        self.assertTrue(validate_recording(r).valid)
        for field in ("taxonomySnapshot", "timeZoneIdentifier", "synthetic"):
            broken = copy.deepcopy(r);broken["metadata"]["sessionInfo"].pop(field)
            self.assertFalse(validate_recording(broken).valid)

    def test_streaming_reader_checks_middle_samples_and_duplicate_keys(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "test.liftr.json"
            r = schema2();r["samples"][50]["rotationRate"]["x"] = "not numeric"
            path.write_text(json.dumps(r));self.assertFalse(validate_file(path).valid)
            good = json.dumps(schema2())
            for text in (good[:-1], good[:-1] + ',"samples":[]}', good.replace('"timestamp": 100.0', '"timestamp":100.0,"timestamp":100.1')):
                path.write_text(text);self.assertFalse(validate_file(path).valid)

    def test_zip_valid_unknown_labels_and_hashes(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "session.liftr.zip"
            archive(path, *payload())
            report = validate_file(path)
            self.assertTrue(report.valid, report.errors)
            self.assertEqual(report.sample_count, 101)

    def test_zip_checksum_crc_and_unsafe_members_rejected(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "session.liftr.zip"
            for kwargs in ({"corrupt_checksum": True}, {"extra": True}):
                archive(path, *payload(), **kwargs);self.assertFalse(validate_file(path).valid)
            archive(path, *payload())
            with zipfile.ZipFile(path) as z:
                info = z.getinfo("original.liftr.json")
                offset = info.header_offset + 30 + len(info.filename.encode()) + len(info.extra)
            data = bytearray(path.read_bytes());data[offset + 10] ^= 1;path.write_bytes(data)
            self.assertFalse(validate_file(path).valid)

    def test_zip_semantic_identity_originals_and_effective_labels_checked(self):
        mutations = [
            ("metadata.json", lambda x: x.update(sessionID="99999999-9999-4999-8999-999999999999")),
            ("events.json", lambda x: x[0].update(recordingID="99999999-9999-4999-8999-999999999999")),
            ("effective.json", lambda x: x[0].update(actualReps=99)),
            ("original.json", lambda x: x.append({"id": "forged"})),
            ("journal.json", lambda x: x.update(rawSHA256="0" * 64)),
        ]
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "session.liftr.zip"
            for name, mutate in mutations:
                files, record, session = payload()
                value = json.loads(files[name]);mutate(value);files[name] = json.dumps(value).encode()
                archive(path, files, record, session)
                self.assertFalse(validate_file(path).valid, name)

    def test_raw_review_warning_does_not_reclassify_confirmed_set_labels(self):
        r = schema2();r["metadata"]["labelReviewStatus"] = "unreviewed"
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "session.liftr.zip"
            archive(path, *payload(r))
            report = validate_file(path)
            self.assertTrue(report.valid, report.errors)
            self.assertTrue(any("per-set confirmation/correction provenance" in warning for warning in report.warnings))
            self.assertFalse(any(warning == "Labels have not been reviewed." for warning in report.warnings))

    def test_legacy_whole_second_evidence_matches_canonical_milliseconds_only(self):
        with tempfile.TemporaryDirectory() as directory:
            path=Path(directory)/"session.liftr.zip"
            files, record, session=payload()
            for name in ("metadata.json", "events.json"):
                files[name]=files[name].replace(b"00Z", b"00.000Z").replace(b"02Z", b"02.000Z")
            archive(path, files, record, session)
            self.assertTrue(validate_file(path).valid, validate_file(path).errors)
            changed=json.loads(files["journal.json"])
            changed["events"][0]["createdAt"]="2026-11-07T21:00:02.001Z"
            files["journal.json"]=json.dumps(changed).encode()
            archive(path, files, record, session)
            self.assertFalse(validate_file(path).valid)

    def test_future_manifest_and_missing_journal_fail(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "session.liftr.zip"
            files, record, session = payload();del files["journal.json"]
            archive(path, files, record, session)
            self.assertFalse(validate_file(path).valid)


if __name__ == "__main__":
    unittest.main()

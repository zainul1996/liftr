"""Bounded raw JSON reader: one motion sample is decoded at a time, never the sample array."""
from __future__ import annotations
from array import array
import json
import math
from statistics import median
from typing import TextIO


class JSONInput:
    def __init__(self, source: TextIO):
        from validate_recording import unique_object
        self.source, self.buffer, self.at, self.eof = source, "", 0, False
        self.decoder = json.JSONDecoder(object_pairs_hook=unique_object)

    def fill(self):
        self.buffer = self.buffer[self.at:] + self.source.read(65536)
        self.at = 0
        if len(self.buffer) > 16_777_216:
            raise ValueError("JSON value exceeds 16 MiB limit")

    def peek(self):
        while True:
            while self.at < len(self.buffer) and self.buffer[self.at].isspace():
                self.at += 1
            if self.at < len(self.buffer):
                return self.buffer[self.at]
            old = len(self.buffer) - self.at
            self.fill()
            if len(self.buffer) == old:
                return None

    def expect(self, char):
        if self.peek() != char:
            raise ValueError(f"expected {char!r}")
        self.at += 1

    def value(self):
        self.peek()
        while True:
            try:
                value, end = self.decoder.raw_decode(self.buffer, self.at)
                self.at = end
                return value
            except json.JSONDecodeError:
                remaining = len(self.buffer) - self.at
                self.fill()
                if len(self.buffer) == remaining:
                    raise ValueError("truncated or malformed JSON") from None


def validate_stream(source: TextIO, context=None):
    from validate_recording import validate_recording
    reader = JSONInput(source)
    reader.expect("{")
    document, seen = {}, set()
    first = last = None
    count = 0
    errors = []
    # Only timing scalars are retained (8 bytes/interval), not 13-channel sample objects.
    intervals = array("d")
    while reader.peek() != "}":
        key = reader.value()
        if not isinstance(key, str) or key in seen:
            raise ValueError("invalid or duplicate root key")
        seen.add(key)
        reader.expect(":")
        if key == "samples":
            reader.expect("[")
            while reader.peek() != "]":
                sample = reader.value()
                try:
                    if not isinstance(sample, dict):
                        raise ValueError("sample must be object")
                    values = [sample["timestamp"]]
                    for channel in ("userAcceleration", "rotationRate", "gravity", "attitude"):
                        axes = ("x", "y", "z", "w") if channel == "attitude" else ("x", "y", "z")
                        values.extend(sample[channel][axis] for axis in axes)
                    if not all(type(v) in (int, float) and math.isfinite(v) for v in values):
                        raise ValueError("non-finite or nonnumeric channel")
                    if sample["timestamp"] < 0 or last and sample["timestamp"] <= last["timestamp"]:
                        raise ValueError("timestamps must strictly increase")
                    if abs(math.hypot(*(sample["attitude"][a] for a in ("x", "y", "z", "w"))) - 1) > 0.05:
                        raise ValueError("nonunit quaternion")
                    if last:
                        intervals.append(sample["timestamp"] - last["timestamp"])
                    if first is None:
                        first = sample
                    last = sample
                except (KeyError, TypeError, ValueError, OverflowError) as exc:
                    if len(errors) < 100:
                        errors.append(f"samples[{count}]: {exc}")
                count += 1
                if reader.peek() != ",":
                    break
                reader.expect(",")
                if reader.peek() == "]":
                    raise ValueError("trailing sample comma")
            reader.expect("]")
        else:
            document[key] = reader.value()
        if reader.peek() != ",":
            break
        reader.expect(",")
        if reader.peek() == "}":
            raise ValueError("trailing object comma")
    reader.expect("}")
    if reader.peek() is not None or not {"metadata", "samples", "annotations"} <= seen:
        raise ValueError("trailing data or missing recording fields")
    document["samples"] = [first, last] if count >= 2 and first and last else []
    if context is not None:
        context.update(metadata=document.get("metadata"), annotations=document.get("annotations"),
                       first_timestamp=first["timestamp"] if first else None,
                       last_timestamp=last["timestamp"] if last else None)
    report = validate_recording(document)
    report.errors.extend(errors)
    report.sample_count = count
    report.warnings = [w for w in report.warnings if "Observed sample rate" not in w and "sample gaps" not in w]
    if first and last and last["timestamp"] > first["timestamp"]:
        report.observed_hz = (count - 1) / (last["timestamp"] - first["timestamp"])
    if intervals:
        report.median_interval_seconds = median(intervals)
        target = document.get("metadata", {}).get("sensorConfiguration", {}).get("targetHz")
        if type(target) in (int, float) and math.isfinite(target) and target > 0:
            report.gap_count = sum(delta > 2.5 / target for delta in intervals)
            if report.gap_count:
                report.warnings.append(f"{report.gap_count} sample gaps exceed 2.5 target intervals.")
            if report.observed_hz and abs(report.observed_hz-target)/target > 0.1:
                report.warnings.append("Observed sample rate differs from target by more than 10%.")
    return report

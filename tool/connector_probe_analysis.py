#!/usr/bin/env python3
"""Measures a connector-probe screenshot against the CameraProjection values
its run printed, per docs/connector-probe-spec.md.

Usage:
    tool/connector_probe_analysis.py --png screenshots/<run>/<probe>.png \
        --log <run's console output, redirected to a file>

The log is whatever the test run printed to the console (via `flutter test`
or `flutter drive`); only lines carrying a `PROBE_DATA <json>` payload are
read, so it is fine to hand over the entire run's output unfiltered
(including any `flutter: ` device-log prefix a real run adds ahead of it).

Exit code is non-zero only when the scan itself failed (no header found, the
PNG can't be decoded, none of the probe's colours were found anywhere, or the
PNG's own pixel scale doesn't match the header's devicePixelRatio closely
enough to trust a logical-pixel conversion) — never for a measured/expected
mismatch, which is the data this tool exists to produce.
"""

from __future__ import annotations

import argparse
import json
import sys
from dataclasses import dataclass
from itertools import pairwise

import numpy as np
from PIL import Image

# Per-column fill colour for the ratio and anchor probes — colour encodes
# column, so a blob's colour alone says which column it belongs to. Keyed by
# role, then column index.
_RATIO_SIZE_COLORS: dict[int, tuple[int, int, int]] = {
    0: (255, 255, 0),  # yellow
    1: (0, 128, 255),  # blue
}
_RATIO_OFFSET_COLORS: dict[int, tuple[int, int, int]] = {
    0: (255, 128, 0),  # orange
    1: (160, 0, 255),  # purple
}
_ANCHOR_STRIP_COLORS: dict[int, tuple[int, int, int]] = {
    0: (0, 255, 0),  # green
    1: (0, 255, 128),  # spring green
}

# The translate probe's colours don't encode column — the same magenta/cyan
# pair is drawn at every grid cell.
_TRANSLATE_MAGENTA = (255, 0, 255)
_TRANSLATE_CYAN = (0, 255, 255)

# Drawn geometry from connector-probe-spec.md — the analysis side's own copy,
# since the log carries measurements, not the nominal sizes they're checked
# against.
_RATIO_STRIP_WIDTH_PX = 120.0
_RATIO_OFFSET_PX = 80.0
_TRANSLATE_OFFSET_PX = 120.0

_COLOR_TOLERANCE = 12
_MIN_BLOB_AREA = 20
_SCALE_MISMATCH_TOLERANCE = 0.02  # relative, either axis

# A measured/expected/delta row: (row, col, metric, measured, expected, delta).
Row = tuple[int, int, str, "float | None", "float | None", "float | None"]


class ScanFailure(Exception):
    """A failure in locating or interpreting the data itself — the only
    condition this tool exits non-zero for."""


@dataclass
class Blob:
    min_x: int
    max_x: int
    min_y: int
    max_y: int
    centroid_x: float
    centroid_y: float
    area: int


def _parse_log(path: str) -> tuple[dict, list[dict]]:
    header: dict | None = None
    anchors: list[dict] = []
    try:
        with open(path, encoding="utf-8") as f:
            lines = f.readlines()
    except OSError as e:
        raise ScanFailure(f"could not read log {path!r}: {e}") from e

    marker = "PROBE_DATA"
    for line in lines:
        idx = line.find(marker)
        if idx == -1:
            continue
        payload = line[idx + len(marker) :].strip()
        try:
            obj = json.loads(payload)
        except json.JSONDecodeError:
            continue
        if obj.get("kind") == "header":
            header = obj
        elif obj.get("kind") == "anchor":
            anchors.append(obj)

    if header is None:
        raise ScanFailure(f"no PROBE_DATA header line found in {path!r}")
    if not anchors:
        raise ScanFailure(f"no PROBE_DATA anchor lines found in {path!r}")
    return header, anchors


def _color_mask(pixels: np.ndarray, color: tuple[int, int, int]) -> np.ndarray:
    diff = np.abs(pixels.astype(np.int16) - np.array(color, dtype=np.int16))
    return np.all(diff <= _COLOR_TOLERANCE, axis=-1)


def _find_blobs(mask: np.ndarray) -> list[Blob]:
    """4-connected components over a boolean mask.

    Flood fill restricted to the mask's own True pixels rather than a
    scipy.ndimage.label call — the spec keeps this tool to PIL + numpy, and a
    handful of solid-colour rectangles leaves the mask sparse enough (a few
    thousand pixels against a multi-megapixel frame) that a plain Python
    flood fill over just those points costs nothing noticeable.
    """
    ys, xs = np.nonzero(mask)
    points = set(zip(ys.tolist(), xs.tolist()))
    visited: set[tuple[int, int]] = set()
    blobs: list[Blob] = []

    for start in points:
        if start in visited:
            continue
        visited.add(start)
        stack = [start]
        comp_ys: list[int] = []
        comp_xs: list[int] = []
        while stack:
            y, x = stack.pop()
            comp_ys.append(y)
            comp_xs.append(x)
            for dy, dx in ((1, 0), (-1, 0), (0, 1), (0, -1)):
                neighbor = (y + dy, x + dx)
                if neighbor in points and neighbor not in visited:
                    visited.add(neighbor)
                    stack.append(neighbor)
        if len(comp_ys) < _MIN_BLOB_AREA:
            continue
        blobs.append(
            Blob(
                min_x=min(comp_xs),
                max_x=max(comp_xs),
                min_y=min(comp_ys),
                max_y=max(comp_ys),
                centroid_x=sum(comp_xs) / len(comp_xs),
                centroid_y=sum(comp_ys) / len(comp_ys),
                area=len(comp_ys),
            )
        )
    return blobs


def _match_grid(
    blobs: list[Blob], candidate_anchors: list[dict], scale_x: float
) -> dict[tuple[int, int], Blob | None]:
    """Assigns each blob to the (row, col) grid cell it belongs to, among
    candidate_anchors (every anchor this colour is expected to appear at).

    Blobs are grouped by nearest EXPECTED column centre — each column's own
    logged `sx`, a constant every row in that column shares by construction —
    rather than by nearest blob-to-blob distance: a shifted blob (translate's
    cyan, or ratio's offset strip) can sit closer to a neighbouring row's
    unshifted blob than to its own once the shift is large enough relative to
    row spacing, so matching against a per-column constant sidesteps that
    row collision instead of trying to resolve it out of blob-to-blob
    proximity. Within a column, blobs are then ranked top-to-bottom and
    zipped against that column's rows in the same order — the intra-column
    vertical order can't invert even when the row collision above is live,
    since every blob of one colour in one column moves by approximately the
    same amount.

    Colour already picks the column for the `ratio`/`anchor` probes (a
    single-colour candidate set here has one distinct column, so the
    grouping step is a no-op); the `translate` probe is the case that needs
    it, since magenta/cyan span every column.
    """
    cols = sorted({a["col"] for a in candidate_anchors})
    col_x = {c: next(a["sx"] for a in candidate_anchors if a["col"] == c) for c in cols}

    buckets: dict[int, list[Blob]] = {c: [] for c in cols}
    for b in blobs:
        nearest_col = min(cols, key=lambda c: abs(b.centroid_x - col_x[c] * scale_x))
        buckets[nearest_col].append(b)

    result: dict[tuple[int, int], Blob | None] = {}
    for c in cols:
        rows_for_col = sorted(
            (a for a in candidate_anchors if a["col"] == c), key=lambda a: a["row"]
        )
        ranked_blobs = sorted(buckets[c], key=lambda b: b.centroid_y)
        for i, anchor in enumerate(rows_for_col):
            result[(anchor["row"], c)] = (
                ranked_blobs[i] if i < len(ranked_blobs) else None
            )
    return result


def _match_grid_by_position(
    blobs: list[Blob], candidate_anchors: list[dict], scale_x: float, scale_y: float
) -> dict[tuple[int, int], Blob | None]:
    """Assigns blobs to (row, col) by nearest expected screen position.

    Only valid for a colour that isn't itself displaced from its own anchor
    (no `icon-offset`, no `icon-translate`) — ratio's size strip, the anchor
    probe's strip, and translate's magenta control all draw at their exact
    anchor coordinate, so the log's own `sx`/`sy` is a reliable prediction of
    where the blob actually lands regardless of how badly the thing under
    test (an offset or a translate) is scaled. That reliability is what
    `_match_grid`'s rank order can't assume for a displaced colour — but it
    also means this function, unlike rank order, tolerates a blob missing
    from the middle of the sequence rather than only from the end, since it
    never assumes the blobs it did find are a contiguous run from the top.
    """
    cols = sorted({a["col"] for a in candidate_anchors})
    col_x = {c: next(a["sx"] for a in candidate_anchors if a["col"] == c) for c in cols}

    buckets: dict[int, list[Blob]] = {c: [] for c in cols}
    for b in blobs:
        nearest_col = min(cols, key=lambda c: abs(b.centroid_x - col_x[c] * scale_x))
        buckets[nearest_col].append(b)

    result: dict[tuple[int, int], Blob | None] = {}
    for c in cols:
        anchors_for_col = sorted(
            (a for a in candidate_anchors if a["col"] == c), key=lambda a: a["row"]
        )
        rows_y = sorted(a["sy"] for a in anchors_for_col)
        # Half the tightest gap between two rows in this column, in device
        # px — a genuinely missing blob must not be allowed to "borrow" a
        # neighbouring row's, so a candidate further than this from its
        # anchor's own expected y is left unmatched rather than assigned.
        row_gaps = [b - a for a, b in pairwise(rows_y)]
        max_offset_px = (min(row_gaps) / 2 * scale_y) if row_gaps else float("inf")

        available = list(buckets[c])
        for anchor in anchors_for_col:
            expected_y = anchor["sy"] * scale_y
            nearest = min(
                available, key=lambda b: abs(b.centroid_y - expected_y), default=None
            )
            if (
                nearest is not None
                and abs(nearest.centroid_y - expected_y) <= max_offset_px
            ):
                result[(anchor["row"], c)] = nearest
                available.remove(nearest)
            else:
                result[(anchor["row"], c)] = None
    return result


def _fmt(value: float | None) -> str:
    return "n/a" if value is None else f"{value:.4f}"


def _print_table(probe: str, rows: list[Row]) -> None:
    print(f"probe: {probe}")
    widths = (10, 16, 10, 10, 10)
    header_cells = ("anchor", "metric", "measured", "expected", "delta")
    header_line = "  ".join(f"{c:>{w}}" for c, w in zip(header_cells, widths))
    print(header_line)
    print("-" * len(header_line))
    for row, col, metric, measured, expected, delta in sorted(
        rows, key=lambda r: (r[0], r[1], r[2])
    ):
        cells = (
            f"{row}-{col}",
            metric,
            _fmt(measured),
            _fmt(expected),
            _fmt(delta),
        )
        print("  ".join(f"{c:>{w}}" for c, w in zip(cells, widths)))


def _build_ratio_rows(
    anchors: list[dict], pixels: np.ndarray, scale_x: float, scale_y: float
) -> list[Row]:
    size_grid: dict[tuple[int, int], Blob | None] = {}
    offset_grid: dict[tuple[int, int], Blob | None] = {}
    for col, size_color in _RATIO_SIZE_COLORS.items():
        candidates = [a for a in anchors if a["col"] == col]
        size_grid.update(
            _match_grid_by_position(
                _find_blobs(_color_mask(pixels, size_color)),
                candidates,
                scale_x,
                scale_y,
            )
        )
    for col, offset_color in _RATIO_OFFSET_COLORS.items():
        candidates = [a for a in anchors if a["col"] == col]
        offset_grid.update(
            _match_grid(
                _find_blobs(_color_mask(pixels, offset_color)), candidates, scale_x
            )
        )

    rows: list[Row] = []
    for anchor in anchors:
        key = (anchor["row"], anchor["col"])
        expected = anchor["scale"]
        size_blob = size_grid.get(key)
        offset_blob = offset_grid.get(key)

        size_ratio = None
        if size_blob is not None:
            width_px = size_blob.max_x - size_blob.min_x + 1
            size_ratio = (width_px / scale_x) / _RATIO_STRIP_WIDTH_PX
        rows.append(
            (
                *key,
                "size_ratio",
                size_ratio,
                expected,
                None if size_ratio is None else size_ratio - expected,
            )
        )

        offset_ratio = None
        if size_blob is not None and offset_blob is not None:
            separation_px = size_blob.centroid_y - offset_blob.centroid_y
            offset_ratio = (separation_px / scale_y) / _RATIO_OFFSET_PX
        rows.append(
            (
                *key,
                "offset_ratio",
                offset_ratio,
                expected,
                None if offset_ratio is None else offset_ratio - expected,
            )
        )
    return rows


def _build_translate_rows(
    anchors: list[dict], pixels: np.ndarray, scale_x: float, scale_y: float
) -> list[Row]:
    magenta_grid = _match_grid_by_position(
        _find_blobs(_color_mask(pixels, _TRANSLATE_MAGENTA)), anchors, scale_x, scale_y
    )
    cyan_grid = _match_grid(
        _find_blobs(_color_mask(pixels, _TRANSLATE_CYAN)), anchors, scale_x
    )

    rows: list[Row] = []
    for anchor in anchors:
        key = (anchor["row"], anchor["col"])
        magenta_blob = magenta_grid.get(key)
        cyan_blob = cyan_grid.get(key)

        vertical_ratio = None
        horizontal_px = None
        if magenta_blob is not None and cyan_blob is not None:
            separation_px = magenta_blob.centroid_y - cyan_blob.centroid_y
            vertical_ratio = (separation_px / scale_y) / _TRANSLATE_OFFSET_PX
            horizontal_px = (cyan_blob.centroid_x - magenta_blob.centroid_x) / scale_x

        rows.append(
            (
                *key,
                "vertical_ratio",
                vertical_ratio,
                1.0,
                None if vertical_ratio is None else vertical_ratio - 1.0,
            )
        )
        rows.append(
            (
                *key,
                "horizontal_displacement_px",
                horizontal_px,
                0.0,
                horizontal_px,
            )
        )
    return rows


def _build_anchor_rows(
    anchors: list[dict], pixels: np.ndarray, scale_x: float, scale_y: float
) -> list[Row]:
    grid: dict[tuple[int, int], Blob | None] = {}
    for col, color in _ANCHOR_STRIP_COLORS.items():
        candidates = [a for a in anchors if a["col"] == col]
        grid.update(
            _match_grid(_find_blobs(_color_mask(pixels, color)), candidates, scale_x)
        )

    rows: list[Row] = []
    for anchor in anchors:
        key = (anchor["row"], anchor["col"])
        expected = anchor["sy"]
        blob = grid.get(key)
        measured = None if blob is None else blob.max_y / scale_y
        rows.append(
            (
                *key,
                "bottom_edge_y",
                measured,
                expected,
                None if measured is None else measured - expected,
            )
        )
    return rows


def _probe_colors(probe: str) -> list[tuple[str, tuple[int, int, int]]]:
    """Every (name, colour) this probe draws with — used only to detect the
    total-scan-failure case (nothing of any expected colour found at all)."""
    if probe == "ratio":
        return [(f"size_col{c}", color) for c, color in _RATIO_SIZE_COLORS.items()] + [
            (f"offset_col{c}", color) for c, color in _RATIO_OFFSET_COLORS.items()
        ]
    if probe == "translate":
        return [("magenta", _TRANSLATE_MAGENTA), ("cyan", _TRANSLATE_CYAN)]
    if probe == "anchor":
        return [(f"strip_col{c}", color) for c, color in _ANCHOR_STRIP_COLORS.items()]
    raise ScanFailure(f"unknown probe {probe!r}")


def _run(png_path: str, log_path: str) -> None:
    header, anchors = _parse_log(log_path)
    probe = header.get("probe")
    if probe not in ("ratio", "translate", "anchor"):
        raise ScanFailure(f"unknown probe {probe!r} in header")

    try:
        image = Image.open(png_path).convert("RGB")
    except OSError as e:
        raise ScanFailure(f"could not open PNG {png_path!r}: {e}") from e
    pixels = np.asarray(image)
    png_height, png_width = pixels.shape[0], pixels.shape[1]

    viewport = header["viewport"]
    device_pixel_ratio = header["devicePixelRatio"]

    # The rig's actual capture path (`binding.takeScreenshot`, an
    # engine-surface grab) is not the `adb exec-out screencap` route
    # docs/connector-probe-spec.md assumes — measuring each axis' own
    # px-per-logical-px straight off the PNG works regardless of which
    # mechanism produced it, and cross-checking against devicePixelRatio
    # still catches a genuinely wrong conversion rather than silently
    # trusting either number.
    scale_x = png_width / viewport["width"]
    scale_y = png_height / viewport["height"]
    for axis, measured_scale in (("x", scale_x), ("y", scale_y)):
        relative_diff = abs(measured_scale - device_pixel_ratio) / device_pixel_ratio
        if relative_diff > _SCALE_MISMATCH_TOLERANCE:
            raise ScanFailure(
                f"PNG {axis}-scale {measured_scale:.4f} does not match header "
                f"devicePixelRatio {device_pixel_ratio:.4f} (png "
                f"{png_width}x{png_height}, viewport {viewport['width']}x{viewport['height']})"
            )

    colors = _probe_colors(probe)
    if all(len(_find_blobs(_color_mask(pixels, color))) == 0 for _, color in colors):
        raise ScanFailure(
            f"no pixels found for any of {probe}'s colours "
            f"({', '.join(f'{n}={c}' for n, c in colors)})"
        )

    if probe == "ratio":
        rows = _build_ratio_rows(anchors, pixels, scale_x, scale_y)
    elif probe == "translate":
        rows = _build_translate_rows(anchors, pixels, scale_x, scale_y)
    else:
        rows = _build_anchor_rows(anchors, pixels, scale_x, scale_y)

    _print_table(probe, rows)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--png", required=True, help="screenshot from the probe run")
    parser.add_argument("--log", required=True, help="console output from the same run")
    args = parser.parse_args()

    try:
        _run(args.png, args.log)
    except ScanFailure as e:
        print(f"SCAN FAILURE: {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

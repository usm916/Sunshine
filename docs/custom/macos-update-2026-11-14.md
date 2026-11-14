# macOS custom update — 2026-11-14

## Sources and preserved behavior

Official Sunshine master: `657f9b68` (SunshineStream/Sunshine), fetched 2026-11-14 JST.
Includes native VideoToolbox #6086 (`207a4b6d`), ScreenCaptureKit #5511
(`d4832611`), sleeping-display probe fix #6090 (`907b5db7`), and the
10-bit capability probe fix #5690 (`1582fffb`).

Merged onto the existing custom history, including the macOS clipboard settings
visibility fix. Clipboard v1, direction selection, private-pasteboard worker,
audio generation fencing, low-bandwidth policy/telemetry, cursor focus, viewport
crop and monitor-switch code remain. Windows-only rendering features remain
Windows-only; this update does not claim their macOS implementation.

The host common library merges upstream `94c65fd364d17b223f00a8763c9a5d94a66cb8dd`
with the existing clipboard extension at `15a7373`. Existing iOS and macOS clients
are not modified. The clipboard v1 wire format and limits remain unchanged; the
host and older clients intentionally no longer have identical common-library SHAs.
The historical matching-SHA package/pair checker will need an explicit compatible
pair update before producing a new two-application distribution.

## Additional boundary fixes

The native VideoToolbox AVCC converter rejects empty data buffers and preserves
its caller's output on failure. H.264 frame-rate limit arithmetic widens dimensions
before adding macroblock padding to prevent signed overflow for oversized values.
Regression tests cover both cases. An opt-in hardware test submits 32 frames each
for H.264, HEVC and Main10, requests IDRs twice, checks packet numbering and leading
parameter sets, and releases the original capture image before encoding to check
retained-buffer ownership.

## Validation

Native build succeeded. 253 selected regressions / 40 suites passed, including
19 VideoToolbox boundary tests and the macOS private-pasteboard tests. The opt-in
hardware test passed for all three codecs (96 frames total). Web: 230 tests /
16 files passed. The merged common library built, and clipboard protocol validation
passed. Cross-device
Windows/iOS playback and clipboard round trips require a connected client and are
not inferred from unit tests or a successful host startup.

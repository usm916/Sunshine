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

## Installed application

Installed `/Applications/Sunshine Custom.app`, version `2026.1114.1`, built from
`d44b5fe930002cfb95f413f9b2a214e385d408b3`. Signed with the existing Developer ID.
The dependency audit found 72 Mach-O files, 162 embedded references and no external
non-system dependencies. Signature verification and `--help` passed.

The existing user LaunchAgent was restarted. Startup reported `h264_vt` and
`hevc_vt`, including successful 10-bit probing; the Web UI returned its normal
unauthenticated HTTP 401. `sunshine.conf` was byte-for-byte unchanged and still
contains `clipboard_mode = bidirectional`. Configuration, pairing data and the
previous application were backed up privately under the user's SunshineCustom
application-support directory (`backup-update-20261114`). No settings or keys are
included in this repository.

The log warns that the optional Virtual HID Broker version is unknown; the existing
configuration disables controllers and the CoreGraphics keyboard/mouse backend
initializes. A gamepad driver installation was not performed. Cross-device video,
input and clipboard remain to be verified with the user's Moonlight client.

A signed standalone application is retained at
`mac-distribution/20261114-arm64/Sunshine Custom.app` in the parent workspace.
It has not been Apple-notarized; the older two-application DMG is unchanged.

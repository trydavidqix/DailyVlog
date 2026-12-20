# Contributing to Daily Vlog

Start with a [known limitation](Docs/ROADMAP.md) or an issue you can reproduce. For a new capture mode, describe the intended files and the device constraints before writing code. Use [private reporting](SECURITY.md) for security or privacy issues.

## Choose a test path

| Change | Run from the repository root | What it checks |
| --- | --- | --- |
| Framing, timing, adaptation | `swift test` with Swift 5.9 or newer | Core logic without a camera |
| Sync analysis | `python Scripts/test-sync.py` | Synthetic MOV pairs with known faults |
| Recording and export | `python3 Scripts/test-recorder.py` on macOS with Xcode | AVFoundation writer tests |
| iOS integration | `bash Scripts/test-simulator.sh` on macOS with Xcode | Simulator build and tests |
| Camera, preview, thermals | [Device calibration](Docs/auditoria/CALIBRACAO-IPHONE.md) | Capture under real hardware constraints |

The synthetic check needs Python 3, NumPy, FFmpeg and ffprobe on PATH. The FFmpeg build must include prores_ks, libx264 and AAC. Run the default short cases first. Extended tests can use substantial storage.

## Submit a change

1. Fork the repository and branch from `main` in your fork. Keep each patch focused on one behavior.
2. Follow the surrounding Swift style with four spaces, UpperCamelCase types and lowerCamelCase members. Keep device-independent calculations in `Core/`. Add a descriptive `test…` case in `Tests/CoreTests/` or `Tests/DeviceTests/`.
3. Preserve existing library items and signing settings. Document borrowed code with its license and source revision in [provenance](Docs/PROVENANCE.md).
4. Open a pull request against `main`. Include the issue if available, expected behavior, commands run and gaps. Separate device results from simulations. Use synthetic images for UI changes.

For recording fixes, compare both output files. Report the first and last audio and video timestamps, the largest video gap, and how the recording ended. Measure screen presentation separately from saved frames.

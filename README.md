# Daily Vlog

**One recording. Two formats. Zero extra work.**

[![License: MIT](https://img.shields.io/badge/license-MIT-18c9bd.svg)](LICENSE)
[![iOS 17+](https://img.shields.io/badge/iOS-17%2B-24292f.svg)](https://developer.apple.com/ios/)
[![Swift](https://img.shields.io/badge/Swift-native-F05138.svg)](https://www.swift.org/)
[![Status: active development](https://img.shields.io/badge/status-active%20development-0e8a16.svg)](Docs/V0.2.0.md)

Daily Vlog (formerly AppCam) is a native iOS camera project designed for content creators who want to capture horizontal and vertical videos simultaneously, without recording or editing the same content twice.

Built with Swift, SwiftUI, AVFoundation, Metal and VideoToolbox.

No ads. No subscriptions. No watermarks. No mandatory cloud processing.

## Why Daily Vlog?

Content creators frequently need different video formats for different social platforms. Daily Vlog aims to simplify this workflow by producing independent, synchronized recordings in a single capture session.

| Platform | Aspect ratio | Target resolution |
|---|---|---|
| YouTube | 16:9 | 4K (3840 × 2160) |
| TikTok | 9:16 | 1080p (1080 × 1920) |
| Instagram Reels | 9:16 | 1080p |
| YouTube Shorts | 9:16 | 1080p |

The goal is simple: open the camera, press record and let the application handle the rest.

## Current features

- Simultaneous horizontal and vertical recording with two independent output files.
- Live previews for both aspect ratios.
- Front and rear camera support, and MultiCam camera pairs on compatible devices.
- Independent resolution and frame-rate settings, including 1080p and 4K.
- PAL frame rates (25 and 50 FPS), where supported.
- H.264 and HEVC encoding with hardware-accelerated image processing.
- Capability-gated Apple Log support; real-source color fidelity still requires validation.
- Photo and video capture.
- Automatic saving to the iOS Photos library with permission.
- Shared audio samples and coordinated video timestamps.
- Thermal monitoring, adaptive recording quality and local media recovery.
- No external package dependencies for the current Xcode project.

In the current MultiCam implementation, the first sensor feeds the horizontal output and the second feeds the vertical output. Four independent outputs from two cameras are a roadmap item, not an available feature.

Availability depends on the device, camera configuration and sustained processing capacity. The current documented version is **0.2.0, build 7**.

## Development roadmap

| Area | Planned work |
|---|---|
| Intelligent camera | Automatic lighting/scene detection, exposure, white balance, focus, noise reduction and adaptive image optimization |
| Stabilization | Automatic motion compensation for walking and movement, plus horizon leveling |
| Subject tracking | On-device face/body detection, subject locking and smooth automatic vertical reframing |
| Intelligent audio | External microphone routing, automatic gain, wind/noise reduction and internal audio capture where permitted and supported |
| Camera modes | Expanded front + rear recording, with a target of four independent files where feasible |
| Interface | Minimalist portrait UI with a 9:16 preview above a 16:9 preview, one record button, audio meter, histogram, clipping warning and automatic framing guides |

Planned features require implementation and physical-device validation. The app does not automatically publish content to social platforms.

## Architecture

| Technology | Purpose |
|---|---|
| Swift and SwiftUI | Application logic and native interface |
| AVFoundation | Camera and audio capture |
| Metal | GPU-accelerated image processing |
| VideoToolbox | Hardware video encoding |
| Core Motion | Device orientation and horizon assistance |
| PhotoKit | Media library integration |
| XCTest | Automated testing |
| GitHub Actions | Reproducible iOS builds and simulator tests |

The application separates camera hardware, image processing, recording, audio, diagnostics, media storage and interface components. The core package can be tested independently.

## Device validation

Primary development device: iPhone 16 Pro (A18 Pro).

- Version 0.1.0: independent horizontal and vertical files were confirmed; recording at 4K30 was reported to work for five minutes without reported thermal or recording issues.
- Version 0.2.0, build 5: short mixed-resolution tests (horizontal 4K + vertical 1080p) at 30 and 50 FPS showed no frame loss in the documented tests.
- Version 0.2.0, build 6: 50 automated simulator tests passed.
- Sustained 4K + 1080p at 60 FPS and dual 4K60 remain performance challenges.

Simulator tests do not replace physical-camera validation. A 4K output file can contain upscaled detail after cropping; resolution labels do not imply native 4K detail in both orientations.

See the [version 0.2.0 test and performance notes](Docs/V0.2.0.md) and [validation plan](Docs/VALIDATION.md).

## Getting started

Requirements: a Mac with a compatible Xcode installation, an Apple development account for signing, and an iPhone running iOS 17 or later for physical-camera testing.

```bash
git clone https://github.com/trydavidqix/AppCam.git
cd AppCam
open AppCam.xcodeproj
```

Select the **AppCam** scheme, configure your signing team in Xcode, connect your iPhone and run. Grant camera and microphone access and, if desired, permission to add recordings to Photos.

The existing project and scheme names remain AppCam for build compatibility. Existing installations must keep the original bundle identifier and signing team when updating in place.

Start with horizontal 4K + vertical 1080p at 30 FPS, and select higher frame rates only when the device supports them. See [iOS build documentation](Docs/IOS-BUILD.md) and [implementation notes](Docs/IMPLEMENTATION.md).

## Testing

```bash
swift test
bash Scripts/test-simulator.sh
```

The [iOS workflow](.github/workflows/ios.yml) is manually triggered and includes an unsigned IPA build and simulator tests. Review the workflow inputs and signing requirements before running it.

## Privacy

Daily Vlog is designed for local processing. Recordings and photographs remain on the device. Photos access is optional and is used to save captured media. No advertising SDKs, analytics services or mandatory cloud processing are included in the documented release.

## Contributing

Community contributions are welcome as the project opens to collaboration. Areas of interest include multi-camera capture, GPU and video encoding optimization, on-device computer vision, audio processing, thermal efficiency, accessibility and physical-device compatibility.

When reporting an issue, include the app version, iPhone model, iOS version, camera mode, resolution, frame rate and reproducible steps. Do not include private media, signing credentials or personal device identifiers.

Please preserve upstream license notices in contributions and distinguish simulator results from physical-device measurements.

## Acknowledgments

Daily Vlog uses selected and adapted code from:

- [HorizonCamera](https://github.com/Eabusham2/HorizonCamera)
- [DualCam Studio](https://github.com/mrsathyasankar/dualcam-studio)
- [NextLevel](https://github.com/NextLevel/NextLevel) and documented forks.

See [source provenance](Docs/PROVENANCE.md) and [third-party license notices](Resources/ThirdPartyNotices.txt) for original authors, revisions and attribution.

## License

The project's original code is licensed under the [MIT License](LICENSE). Third-party code retains its original licenses and copyright notices; see the attribution files above.

## Maintainer

[@trydavidqix](https://github.com/trydavidqix)

**Daily Vlog — Record once. Create everywhere.**

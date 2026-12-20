# Daily Vlog

<img src="Docs/Images/DailyVlog-Glass.png" width="104" alt="Daily Vlog app icon">

**One take, two independent videos.** Daily Vlog is an open-source iPhone camera built with SwiftUI and AVFoundation. Record landscape and portrait from one camera, or use the front and rear cameras together on supported devices. Each MOV gets the same microphone feed. Capture works locally without ads, subscriptions or watermarks.

[Build 24 results](Docs/BUILD-24.md) · [Documentation](Docs/README.md) · [Roadmap](Docs/ROADMAP.md) · [Contribute](CONTRIBUTING.md) · [MIT license](LICENSE)

<p align="center">
  <img src="Docs/Preview/Flutuante.png" width="270" alt="Simulated camera preview with floating front view">
  <img src="Docs/Preview/Dividida.png" width="270" alt="Simulated split camera preview">
  <br><em>Interactive prototype with simulated camera inputs.</em>
</p>

## Explore the project

- **Build on a Mac** with the [Xcode instructions](#build-and-test). Start at 1080p30 and calibrate before selecting higher frame rates.
- **Test without an iPhone** using [synthetic recording pairs](Scripts/test-sync.py). The [test guide](CONTRIBUTING.md) explains how to reproduce missing frames, timing offsets and clipped audio.
- **Follow a frame** from [capture](App/Camera/CaptureEngine.swift) through [composition](App/FramePipeline/ImagePipeline.swift) to [paired recording](App/Recording/PairRecorder.swift). The [Swift package](Package.swift) isolates device-independent logic.

## Try the new camera controls

Download [the standalone HTML demo](https://raw.githubusercontent.com/trydavidqix/DailyVlog/main/Docs/Preview/AppCam.html) and open it locally in a browser. Select **Frente + atrás** and tap the layout button next to settings to switch between a floating selfie and a split screen. The preview simulates both cameras. See [validation and device checks](Docs/Preview/README.md).

## Make your first recording

1. Allow camera and microphone access. Grant add-only Photos access to receive both finished originals automatically. If that fails, check the local library before trying another save.
2. Hold the phone sideways for maximum landscape detail. Use the layout button for stacked views in portrait or side by side in landscape. For the full frame of each file, use split view and enable **Mostrar quadros inteiros** in settings.
3. Start with **two 1080p outputs at 30 FPS**. Tap the format button (e.g. **HD 30**) and select **Calibrar 1080p · 30 e 60 FPS** to compare the main camera with simultaneous rear and front capture. See the [personal calibration guide](Docs/auditoria/CALIBRACAO-IPHONE.md). Select a lens, tap to focus or enable subject tracking and tap a face or body.
4. Pinch either view or open its crop menu. The minimum crop of 1× fills the entire file. Step back or select the ultra-wide camera for more coverage. Sensor zoom affects both views in single-camera mode.
5. To use both cameras, enable **Frente + atrás**. Before recording, tap the aspect ratios above the mode selector and choose the orientation for each camera. Switching the monitor layout during recording leaves both outputs unchanged. MultiCam starts by requesting 1080p30 SDR. Availability depends on the device.
6. Choose **Vídeo** to record, pause and resume the pair. Choose **Foto** for two JPEGs from one matched instant. Guides, meters, zebra and tracking boxes stay on screen.

## Choose a profile

| Use case | Suggested setting | Constraint |
| --- | --- | --- |
| Everyday recording | Two 1080p outputs at 30 FPS | Compare High and Normal at your intended duration |
| Motion under 50 Hz lighting | PAL at 25 or 50 FPS | Requires a compatible sensor and encoder pair |
| Fast movement | Two 1080p outputs at 60 FPS | Confirm both files on this device before a long shoot |
| Two perspectives | MultiCam on supported pairs | Choose the aspect ratio separately for each camera |

The app offers compatible combinations of 24, 25, 30, 50 and 60 FPS. Lower-rate outputs use actual sensor samples. If load rises, the app can finish a pair and start a lighter one. A gap between parts is possible.

## What has been measured?

In the [build 24 device test](Docs/BUILD-24.md) on an iPhone 16 Pro, a single-camera 1080p30 take lasted 18 minutes 12.562 seconds. Each file contained 32,776 frames with matching presentation timestamps and no detected gaps. Both previews averaged 30 FPS with occasional intervals of up to 66.68 ms.

**Known limitation.** Switching apps interrupted recording. Both audio tracks ended 78.78 ms before the video. Automatic delivery to Photos was unconfirmed. Front and rear capture was tested in short takes only. See the [open validation tasks](Docs/ROADMAP.md) and [earlier measurements](Docs/VALIDATION-0.3.md).

## Sound and privacy

Daily Vlog requests audio mixing so other players can keep playing. The physical checks did not detect a music player. Only the selected microphone feeds the MOVs. The microphone can pick up a loudspeaker acoustically. Prefer stereo headphones with the phone microphone, or explicitly select a compatible Bluetooth microphone. Headset bandwidth depends on the active route.

Vision detection, subject association, audio processing and rendering run locally. The app does not identify people or store tracking data with recordings. Files added to Photos follow the owner's Photos and iCloud settings.

## Build and test

Use Xcode 26.3 or a compatible newer toolchain on macOS, with an iOS simulator. The deployment target is iOS 17. The internal project and scheme names remain `AppCam`. For a new device install, select your signing team and a unique bundle identifier locally. For an in-place update, preserve the existing identifier and team.

```bash
git clone https://github.com/trydavidqix/DailyVlog.git
cd DailyVlog
open AppCam.xcodeproj
swift test
bash Scripts/test-simulator.sh
bash Scripts/build-ipa.sh
```

The build script verifies the unsigned iPhone ARM64 package and prints its path. The [manual workflow](.github/workflows/ios.yml) is optional. Signing material, personal media and build artifacts stay outside Git. See [local build notes](Docs/IOS-BUILD.md) and [technical decisions](Docs/DECISIONS-0.3.md).

## Contributing

See the [contribution guide](CONTRIBUTING.md) for test commands and reporting instructions. Report sensitive issues [privately](SECURITY.md).

## Credits and license

Daily Vlog builds on [HorizonCamera](https://github.com/Eabusham2/HorizonCamera), [DualCam Studio](https://github.com/mrsathyasankar/dualcam-studio) and [NextLevel](https://github.com/NextLevel/NextLevel) with selected fork adaptations. See [source provenance](Docs/PROVENANCE.md) and [bundled notices](Resources/ThirdPartyNotices.txt) for revisions, authors and terms.

Original code is available under the [MIT License](LICENSE). Third-party code retains its original licenses and copyright notices.

Maintained by [@trydavidqix](https://github.com/trydavidqix).

# Daily Vlog

<img src="Docs/Images/DailyVlog-Glass.png" width="104" alt="Daily Vlog app icon">

**Record once. Keep two independent videos.** Daily Vlog captures a landscape 16:9 movie and a portrait 9:16 movie on iPhone. Both get the same microphone performance. No ads, subscriptions, watermarks, mandatory cloud services or automatic publishing.

[Version 0.3.0 · build 24](Docs/BUILD-24.md) · [Capture pipeline](Docs/V0.3.0.md) · [Roadmap](Docs/ROADMAP.md) · [MIT license](LICENSE)

<p align="center">
  <img src="Docs/Images/DailyVlog-Interface.png" width="390" alt="Approved promotional artwork of the Daily Vlog dual-view camera">
  <br><em>Promotional artwork. The controls available on an iPhone depend on its active cameras and formats.</em>
</p>

## Try the new camera controls

Open [the interactive preview](Docs/Preview/AppCam.html) offline. Select **Frente + atrás** and tap the layout button next to settings to switch between a floating selfie and a split screen. The preview simulates both cameras. See [validation and device checks](Docs/Preview/README.md).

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

**Measured on an iPhone 16 Pro running iOS 27.2.1.** Build 9 passed 12 physical checks with zero recorded losses. A 15-minute 4K + HD LT take delivered 53,983 frames per file at 59.975 FPS. The files used 27.96 GB. The phone was upright, so the 4K landscape output required upscaling. This test ran on external power. The owner ended the series before the 30-minute step. See [measurements and limitations](Docs/VALIDATION-0.3.md) and [earlier iPhone results](Docs/VALIDATION-0.2.0-7.md).

## Sound and privacy

Daily Vlog requests audio mixing so other players can keep playing. The physical checks did not detect a music player. Only the selected microphone feeds the MOVs. The microphone can pick up a loudspeaker acoustically. Prefer stereo headphones with the phone microphone, or explicitly select a compatible Bluetooth microphone. Headset bandwidth depends on the active route.

Vision detection, subject association, audio processing and rendering run locally. The app does not identify people or store tracking data with recordings. Files added to Photos follow the owner's Photos and iCloud settings.

## Build and test

Use Xcode 26.3 or a compatible newer toolchain on macOS, with an iOS simulator. The deployment target is iOS 17. The internal project and scheme names remain `AppCam`. Keep `dev.appcam.ios` and the existing signing team for an in-place update.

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

Include the app build, device model, iOS version, camera route, profile and reproduction steps in a bug report. Distinguish simulator measurements from physical results. Exclude device IDs, credentials and private recordings. Add a regression test for behavior changes.

## Credits and license

Daily Vlog builds on [HorizonCamera](https://github.com/Eabusham2/HorizonCamera), [DualCam Studio](https://github.com/mrsathyasankar/dualcam-studio) and [NextLevel](https://github.com/NextLevel/NextLevel) with selected fork adaptations. See [source provenance](Docs/PROVENANCE.md) and [bundled notices](Resources/ThirdPartyNotices.txt) for revisions, authors and terms.

Original code is available under the [MIT License](LICENSE). Third-party code retains its original licenses and copyright notices.

Maintained by [@trydavidqix](https://github.com/trydavidqix).

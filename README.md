# Daily Vlog

<img src="Docs/Images/DailyVlog-Icon.png" width="104" alt="Daily Vlog app icon">

**Record once. Keep two independent videos.** Daily Vlog captures a landscape 16:9 movie and a portrait 9:16 movie on iPhone. Both get the same microphone performance. No ads, subscriptions, watermarks, mandatory cloud services or automatic publishing.

[Version 0.3.0 · build 9](Docs/VALIDATION-0.3.md) · [Capture pipeline](Docs/V0.3.0.md) · [Roadmap](Docs/ROADMAP.md) · [MIT license](LICENSE)

<p align="center">
  <img src="Docs/Images/DailyVlog-Interface.png" width="390" alt="Approved promotional artwork of the Daily Vlog dual-view camera">
  <br><em>Promotional artwork. The controls available on an iPhone depend on its active cameras and formats.</em>
</p>

## Make your first recording

1. Allow camera and microphone access. Grant add-only Photos access to receive both finished originals automatically. If that fails, check the local library before trying another save.
2. Hold the phone sideways for maximum landscape detail. The portrait view sits above the landscape view in portrait orientation. Turn the phone sideways for a side-by-side layout, or enable picture-in-picture in settings.
3. Start with **4K horizontal + 1080p vertical at 30 FPS**. Tap the title to set the two outputs. Select a lens, tap to focus or enable subject tracking and tap a face or body.
4. Pinch either view or open its crop menu. A crop of 1× fills that view. Going wider can reveal more of the sensor with black bars. The diagonal arrows indicate upscaling. Sensor zoom affects both views in single-camera mode.
5. Choose **Vídeo** to record, pause and resume the pair. Choose **Foto** for two JPEGs from one matched instant. Guides, meters, zebra and tracking boxes stay on screen.

## Choose a profile

| Use case | Suggested setting | Constraint |
| --- | --- | --- |
| Everyday recording | 4K + 1080p at 30 FPS | A good starting point for storage and heat |
| Motion under 50 Hz lighting | PAL at 25 or 50 FPS | Requires a compatible sensor and encoder pair |
| Fast movement | 4K HEVC + 1080p ProRes 422 LT at 60 FPS | Rear main camera, measured hardware headroom, about 2 GB/min before Photos |
| Two perspectives | MultiCam on supported pairs | First camera feeds landscape, second feeds portrait |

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

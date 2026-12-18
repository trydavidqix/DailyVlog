# Daily Vlog 0.3.0 · Validation

14 December 2026 · [Implementation](V0.3.0.md) · [Roadmap](ROADMAP.md) · [Previous physical tests](VALIDATION-0.2.0-7.md)

## Build 9 · Cadence correction

The new [sensor timing rule](DECISIONS-0.3.md#sensor-time-on-build-9) applies before rendering. Readback now counts gaps of at least 1.5 nominal frame intervals separately in each compressed track. The diagnostics also exercise widening to the actual sensor boundary and returning to fill when the active camera offers room for a wider crop.

| Verification | Result |
| --- | --- |
| Source archive SHA-256 | `7b8b0f1d84db787cb3510506e9daf74d792603aee1ab4e5a26301c2159051870` |
| Unsigned Release SHA-256 | `138b74853999fd4793aa382580747ec26125c274b4d9c67842157f9ee086db98` |
| iOS 26.2 simulator, iPhone 16 Pro · x86_64 | 82 passed, 0 failed, 0 skipped in 21.894 s |
| macOS Intel · SwiftPM Release | 51 passed in 0.247 s |
| macOS Intel · native XCTest with Metal and MOV writers | 26 passed in 19.204 s |
| Release device package | iOS ARM64, SDK 26.2, deployment target 17.0, verified on macOS and Windows |
| Signing and USB update | Same development profile and bundle, verified signature and binary UUID. Build 8 replaced by 9, all 57 existing entries matched by name and size on the connected iPhone. |

Test counts overlap. The new core tests exercise 30 minutes of synthetic timestamps at four sensor clock rates, a real-length gap, rejected timestamps and the half-rate phase. They do not measure sensor delivery. The iOS tests also check that the update accepts compatible encoder measurements without trusting unknown builds or pre-LT results for ProRes.

### Simulator checks outside the 82-test suite

Two extra XCTest cases ran on a separate iOS 26.2 simulator test target with an isolated bundle identifier, synthetic camera input, the build 9 library code and no read permission for Photos. The first attempt on a new simulator was stopped due to heavy host load. Both cases then passed using the existing test simulator.

| Add-only permission | Result |
| --- | --- |
| Denied | Two local JPEGs and two playable MOVs with AAC. No successful Photos delivery was reported. Passed in 8.241 s. |
| Granted | PhotoKit accepted both stills and the video pair. Local originals remained readable, both movie receipts were saved and repeat import of the saved receipt was rejected. Passed in 5.095 s. |

The tests verified the add-only API result and local state without listing the Photos library. They cannot establish actual iPhone Photos visibility or iCloud behavior.

A separate two-process simulator check requested the same audio category, mode and mixing options as the app. A player used generated silent PCM. The system acknowledged the requested mixing flag in both configurations but reported no other audio in either. Playback advanced with mixing on and off, so this control was **inconclusive**. There was no microphone recording, streaming service or Bluetooth device in this test.

### Controlled reproduction on macOS

Two copies of the real recorder consumed the same 1,800 synthetic HD frames and continuous 48 kHz PCM. The simulated sensor ran at 59.9768 FPS with alternating ±10 µs jitter, quantized to 1/60,000 s. The jitter was selected to cross the old rounding boundary. This controlled case reproduces the failure mode, without asserting an exact reconstruction of the physical sensor timestamps.

| Build | Pairs written | Missing intervals reported | Rejected inputs | Largest saved interval | Decoded audio |
| --- | ---: | ---: | ---: | ---: | --- |
| 8 | 1,799 | 2 | 1 | 33.333 ms | Identical on H and V |
| 9 | 1,800 | 0 | 0 | 16.700 ms | Identical on H and V |

Each track lasted 30.01157 seconds with unique increasing video timestamps. All four decoded PCM hashes matched. No GPU or writer refusal occurred. The two offline runs took about 79 seconds each on the Mac. Those timings cannot measure iPhone throughput.

### Build 9 on the wired iPhone 16 Pro

iOS 27.2.1, owner-started diagnostics, 12 passed pairs out of 12 completed steps. The owner stopped the suite after the 15-minute take. The report marks the series as cancelled. The optional 30-minute step never started. HD means 1920 × 1080 for H and 1080 × 1920 for V. 4K means 3840 × 2160 or the portrait equivalent. Across these 12 takes, the app verified 82,818 samples per output over 1,451.284 seconds and removed 40,472,899,720 bytes of trial MOVs. T and P are the peak iOS thermal and camera-pressure classes, respectively. 0 is nominal, 1 fair, 2 serious and 3 critical. They do not represent degrees.

| Camera | H + V | Target | Seconds | Frames H / V | FPS H / V | Losses | Max gap H / V (ms) | Pair (MB) | T / P |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Main | HD + HD | 30 | 10.000 | 300 / 300 | 29.999 / 29.999 | 0 | 33.367 / 33.367 | 28.87 | 0 / 0 |
| Main | HD + HD | 60 | 10.154 | 609 / 609 | 59.975 / 59.975 | 0 | 16.700 / 16.700 | 56.97 | 0 / 0 |
| Front | HD + HD | 30 | 10.167 | 305 / 305 | 29.998 / 29.998 | 0 | 33.367 / 33.367 | 30.88 | 0 / 0 |
| Main + front | HD + HD | 30 | 10.167 | 305 / 305 | 29.999 / 29.999 | 0 | 33.350 / 33.367 | 29.61 | 0 / 0 |
| Main + ultra-wide | HD + HD | 30 | 10.134 | 304 / 304 | 29.999 / 29.999 | 0 | 33.350 / 33.367 | 29.41 | 0 / 0 |
| Main | 4K + HD Log | 30 | 10.167 | 305 / 305 | 29.999 / 29.999 | 0 | 33.367 / 33.367 | 44.31 | 0 / 0 |
| Main | 4K + 4K | 30 | 10.167 | 305 / 305 | 29.999 / 29.999 | 0 | 33.367 / 33.367 | 97.64 | 0 / 0 |
| Main | 4K + HD | 30 | 60.068 | 1802 / 1802 | 29.999 / 29.999 | 0 | 33.367 / 33.367 | 377.75 | 0 / 0 |
| Main | 4K + HD | 50 | 60.003 | 2999 / 2999 | 49.980 / 49.980 | 0 | 20.033 / 20.033 | 617.23 | 0 / 0 |
| Main | 4K + HD LT | 60 | 60.042 | 3601 / 3601 | 59.975 / 59.975 | 0 | 16.700 / 16.700 | 1851.14 | 0 / 0 |
| Main | 4K + HD LT | 60 | 300.125 | 18000 / 18000 | 59.975 / 59.975 | 0 | 16.700 / 16.700 | 9346.28 | 0 / 0 |
| Main | 4K + HD LT | 60 | 900.090 | 53983 / 53983 | 59.975 / 59.975 | 0 | 16.700 / 16.700 | 27962.81 | 1 / 1 |

Both files in each passing pair had strictly increasing sample times with no long intervals. Each carried 48 kHz mono AAC. The largest absolute start or end offset between audio and video in a passing file was 0.0333 ms. Track boundaries alone cannot establish perceptual lip sync. The app confirmed cleanup after each passing step.

HEVC + ProRes 422 LT used the two confirmed hardware encoders. The longest passing LT pair occupied 27.963 GB for 900.090 seconds, about 1.864 GB/min before Photos. It reported 0 writer waits and a peak of 4 pending groups. Battery readings went from 90% to 95% on external power. This run cannot estimate unplugged runtime.

The first take included a pause and resume. On the main, front and both MultiCam routes, the crop exercise confirmed H and V enlargement, reset, wider H and return to fill. Those four shots started in portrait. The vertical view was already at its physical minimum at 1×. The 50 FPS step used the full landscape input. The one-, five- and fifteen-minute 60 FPS takes started with a 90° sensor rotation and required upscaling for H. The 4K + 4K30 trial required upscaling for V. Output dimensions alone do not measure sensor detail.

The 15-minute horizontal file used 6,770,104,406 bytes of HEVC at 3840 × 2160. The vertical file used 21,192,701,999 bytes of LT at 1080 × 1920. Both contained 53,983 unique increasing sample times. The recorded duration was 900.08992 seconds. Audio on each track started at the video origin and ended 0.0333 ms before video. Both thermal and camera-pressure peaks reached fair. The phone was charging at 95%.

Both Apple Log files had HEVC and the expected transfer-function tag. Standard stabilization was active. No external audio player was detected in the twelve steps, and the optional tracking switch was off. The check used disposable files and did not add media to Photos.

## Build 8 identity

The tested snapshot builds locally on an Intel Mac with Xcode 26.3 (17C529) and SDK 26.2. Release targets iPhoneOS arm64, minimum iOS 17.0, with `dev.appcam.ios` unchanged. The unsigned IPA passed structural validation on macOS and Windows. The separate development-signed copy passed strict code and resource verification on the Mac. It reuses the previous provisioning profile, entitlements and team. The executable UUID matches the unsigned binary. Signing and installation are distinct steps.

| Artifact | SHA-256 |
| --- | --- |
| Source archive used for the build | `a8d99976a5f38deadc711dc2304a43cf2f9be1bc617b990a955ba8fdceeadbf1` |
| Unsigned Release IPA | `73c5a4bd9633a2975ceee82a6ccffc577ea626edd49dafe33ab058533f94a2fb` |

The source archive contains the application, resources, package, Xcode project, build scripts, tests and license. Repository documentation and development credentials are excluded.

## Build 8 automated results

| Environment | Scope | Result |
| --- | --- | --- |
| macOS Intel · SwiftPM Debug | Portable logic | 49 passed in 0.743 s |
| macOS Intel · SwiftPM Release | Portable logic | 49 passed in 0.383 s |
| macOS Intel · native XCTest | Synthetic camera inputs, actual Metal and MOV writers | 25 passed in 20.600 s |
| iPhone 16 Pro simulator · iOS 26.2 x86_64 | Xcode Debug app and all tests | 79 passed, 0 failed, 0 skipped in 19.648 s |

These suites overlap. The iOS run contains 49 core tests and 30 device-framework tests. Synthetic movie tests verify real presentation timestamps, distinct frame rates, two AAC tracks, pause offsets, stop while paused, first and last fragments, zoom, rotation and Metal output. They cannot establish sensor frame rate or real-world sound quality.

During development, one simulator writer fixture lost a submitted pair. Its two count assertions and loss assertion failed. The live path now retries transient writer readiness within its existing render window. The fixture also waits for the first uncompressed commit so host initialization does not race the next input. The isolated test passed three consecutive iterations, followed by the full suite. This does not isolate a single hardware cause. A separate motion test caught one impulse being treated as sustained motion. A three-reading median now precedes smoothing and the test passes at two sample rates.

The old 53-test simulator count was recorded on a different SDK. The higher count means additional coverage. Elapsed times between different machines or SDKs are not a performance comparison.

## Physical baseline

| Build | Rear H 4K + V 1080p | Measured rate | Duration | Losses |
| --- | --- | ---: | ---: | ---: |
| 0.2.0 (5) | 30 FPS | 30.00 | 9.90 s | 0 |
| 0.2.0 (5) | 50 FPS | 49.98 | 9.844 s | 0 |
| 0.2.0 (7) | 60 FPS, HEVC + LT, phone sideways | 59.998 | 9.834 s | 0 |
| 0.2.0 (7) | 60 FPS, HEVC + LT, phone upright | 59.978 | 9.887 s | 0 |

Earlier standard 4K + HD at 60 FPS and dual 4K60 lost 87 and 123 pairs respectively on build 5. Only the LT combination has a prior short 60 FPS pass. The original owner-reported five-minute 4K30 trial belongs to 0.1.0.

## Build 8 physical results

The wired iPhone 16 Pro running iOS 27.2.1 reported 0.2.0 (7) before the in-place install and 0.3.0 (8) afterwards. The same 57 entries were present in Documents/Captures with matching names and sizes. This check read no personal footage and does not prove pixel-level integrity.

The owner started the full suite. All eight finalized pairs in the first report passed. The ninth step, 4K + HD at 50 FPS, showed one loss in the last progress sample at 45 s. The report remained in its checking phase after that, without a final track record. No matching app crash or memory termination report was found. The original process changed before inspection. The cause is unresolved. The separate endurance suite preserves the earlier report.

| Source | Outputs and rate | Seconds | Frames per file | Measured FPS | Pair MB |
| --- | --- | ---: | ---: | ---: | ---: |
| Main, one pause | HD + HD 30 | 10.000 | 300 | 29.999 | 29.96 |
| Main | HD + HD 60 | 10.171 | 610 | 59.975 | 56.74 |
| Front | HD + HD 30 | 10.134 | 304 | 29.998 | 30.91 |
| Main + front | HD + HD 30 | 10.167 | 305 | 29.999 | 27.51 |
| Main + ultra-wide | HD + HD 30 | 10.134 | 304 | 29.998 | 28.71 |
| Main, Apple Log | 4K + HD 30 | 10.167 | 305 | 29.999 | 48.07 |
| Main | 4K + 4K 30 | 10.167 | 305 | 29.999 | 96.31 |
| Main | 4K + HD 30 | 60.068 | 1,802 | 29.999 | 373.68 |

All eight used the built-in mic with wind processing and standard stabilization. The two AAC tracks reported 48 kHz mono. Thermal and pressure peaks stayed nominal while charging. Battery readings stayed at 75%. No conclusion about unplugged battery use follows. All completed pairs were removed from the temporary directory after reading. Every step started with a 90° sensor rotation. The horizontal file used upscaling for the 4K steps.

The two MultiCam setups each reported hardware cost 0.50 and pressure costs 0.249 and 0.286 respectively. H and V crop changes and their reset were acknowledged by the engine on rear, front and both MultiCam pairs. The exercise drives the actual crop controls programmatically. Manual touchscreen response requires separate confirmation. Vision reported detections in those four checks and no sustained selected target was recorded. Lighting classifications changed. Visual quality, subject identity continuity and stabilization under real motion remain review items.

The Log trial confirmed HEVC and the Apple Log transfer tag on both tracks. It does not measure color fidelity or prove full-resolution detail after cropping. The other-audio flag was false. No player, Bluetooth or USB microphone was verified in this run.

### One-minute checks before the cadence correction

The subsequent endurance session completed the first three steps. It stopped before extending the LT step. Each file in a pair had the same frame count, duration and maximum gap.

| Rear 4K + HD | Seconds | Frames | Measured FPS | Longest interval | Missing intervals reported | Rejected inputs | MB per pair |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 30 FPS | 60.03490 | 1801 | 29.9992 | 33.367 ms | 0 | 0 | 375.78 |
| 50 FPS | 60.04028 | 3001 | 49.9831 | 20.033 ms | 1 | 0 | 618.15 |
| 60 FPS LT | 60.03990 | 3600 | 59.9601 | 33.350 ms | 2 | 1 | 1873.62 |

All three reported zero capture callbacks for dropped frames, zero GPU and encoder refusals, no audio gaps, nominal thermal and pressure peaks, and removal of the temporary files. The 50 FPS track interval was normal despite the warning. At 60 FPS the measured gap was roughly twice the expected period. The aggregate counters do not establish three separate holes in the files. See the [clock decision](DECISIONS-0.3.md#sensor-time-on-build-9).

### Mac interruption and audio fixture

A separate macOS process used the same recorder and synthetic frames. Abrupt exit after 12.5 seconds of submitted media left 10 seconds readable per file, 300 frames each. Recovery grouped the pair and kept its incomplete status. A second run yielded 1,800 unique increasing timestamps per file over 60 seconds with two pauses. Both decoded PCM hashes matched, audio ended 1.37 ms before video, and counters recorded zero losses or PCM gaps. This offline run took 80.85 seconds on the host. The fixture removed its temporary media.

### iPhone codec capacity

Nine in-memory runs finished with hardware confirmation and nominal thermal state. Both LT and Proxy delivered all 120 frames on both sides for mixed and dual-UHD shapes. At a 60 FPS input cadence each combination finished in approximately 2.002 seconds including drain. At the same synthetic mixed resolution the vertical elementary stream used 49,847,232 bytes for LT and 22,236,512 bytes for Proxy, a 55.4% reduction for this pattern. The four-HD test delivered 120 frames per channel in 4.082 seconds. No camera, microphone, disk writing or scene detail was involved. These measurements do not authorize a new recording preset.

### ProRes storage and detail experiment

A separate macOS Intel fixture created and decoded two vertical 1080 × 1920 MOVs from identical deterministic 8-bit 420v samples. Each contained 24 frames per pattern at 60 FPS. LT used 38,509,415 bytes and Proxy 16,201,887 bytes including container overhead. Proxy reduced this vertical file by 57.9%. No landscape stream or audio is included in this estimate.

| Pattern | Proxy payload reduction | LT luma PSNR | Proxy luma PSNR |
| --- | ---: | ---: | ---: |
| Smooth gradient | 61.0% | 50.01 dB | 49.64 dB |
| Moving edges | 56.9% | 37.65 dB | 26.43 dB |
| Fine texture | 56.1% | 24.64 dB | 16.78 dB |
| Noise in dark tones | 58.2% | 31.09 dB | 28.36 dB |

PSNR uses a 219-code video-range luma excursion and mean squared error over all luma samples in each pattern. Higher values indicate closer sample reconstruction. These artificial patterns stress the encoder and cannot establish how a scene will look on iPhone. The measured edge and detail errors support keeping LT as the production choice and testing 50 FPS for lower storage. All temporary movies were removed.

## Reproducible device procedure

Use a paired wired device and confirm the installed version, existing team, profile expiry and free space. Close the app between diagnostic launches. Record only non-private scenes with permission from everyone present. The diagnostics never need a personal photo library export.

| Launch arguments | Work |
| --- | --- |
| `-DailyVlogCapacity` | In-memory patterns through hardware encoders. Measures LT, Proxy, two UHD streams and four simultaneous HD channels. No camera or microphone. |
| `-DailyVlogSuite checks` | Seven ten-second checks, including independent crop changes, pause, rear and front, MultiCam pairs, Log and dual 4K30 where eligible. |
| `-DailyVlogSuite one` | One minute per supported profile at 30, 50 and 60 FPS, landscape 4K + portrait HD. |
| `-DailyVlogSuite endurance` | One minute at each supported rate followed by the LT duration ladder. |
| `-DailyVlogSuite long` | LT at 60 FPS for 5, 15 and 30 minutes. `five`, `fifteen` and `thirty` select individual steps. |
| `-DailyVlogSuite full` | Checks, one-minute trials and endurance in order. Up to 54 min 10 s of recording plus setup, pauses and reading. |

An owner must explicitly start the physical suite on screen. The test stops on low battery, space or unacceptable load. An unsuccessful sustained LT step prevents further escalation in the same suite. Temporary pairs are read and removed after each step. The 30-minute temporary step requires about 73.2 GB free including margin. Normal use may also require a Photos copy.

Check the aggregate files `Library/Caches/DailyVlog-Capacity.json` and `Library/Caches/DailyVlog-Suite.json`. Record build, route, actual dimensions, codec, sample counts, duration, FPS, largest frame gap, rejected pairs, sensor gaps, track offsets, bytes, battery/charging, stabilization, peak pressure and thermal class. Thermal class is an OS signal, not a sensor temperature in degrees. The other-audio flag cannot identify a player or prove uninterrupted playback.

## Manual acceptance

- Play Apple Music and Spotify separately before launch. Listen during startup, recording, pause, resume, playback and exit. Repeat with a Bluetooth stereo output, optional headset microphone and compatible USB-C input. Compare actual routes and both recordings with a clap in view.
- Check every available front, rear and paired camera. Change only one crop, zoom back to fill, try the widest valid framing, tap for focus and compare with playback. Test portrait, landscape and PiP. Verify no guide is present in either original.
- With consent, select a subject, pan, cross two subjects and introduce a short occlusion. Observe reacquisition and release. Repeat while walking and running in a safe area. Compare dim and bright scenes. Check the horizon against a fixed line.
- Use ordinary Foto and Vídeo for Photos tests. Check that each complete pair appears once. Interrupt a disposable take, reopen the local library and play the recoverable sides. Never erase the existing app or original recordings to perform a test.

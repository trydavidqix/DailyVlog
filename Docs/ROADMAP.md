# Daily Vlog roadmap

[Capture pipeline](V0.3.0.md) · [Latest device results](BUILD-24.md) · [Contributing](../CONTRIBUTING.md)

## Build 24 priorities

1. **Audio at interruption.** Compare normal stop and app switching at 1080p30. Measure the final audio sample against the final video frame in each file. Reproduce the observed 78.78 ms shortfall and test a regression fix.
2. **Front and rear endurance.** Compare a 30-minute run with the single-camera baseline on a supported iPhone. Report thermal state transitions, preview intervals, saved frame gaps and A/V offsets separately.
3. **Photos delivery.** Check interruption recovery with add-only and denied permission. Confirm both originals remain available locally and retries do not duplicate either file.

## Earlier 0.3.0 planning snapshot

The table and device gates below record earlier targets. Use the build-specific logs for completed checks.

| Area | Implementation | Acceptance evidence needed |
| --- | --- | --- |
| Capture | Two MOVs or stills, independent crops, fixed orientation, pause/resume | Real front, rear and supported paired sensors, matched framing and audio after repeated pauses |
| Camera assistance | Native automatic controls, sparse luma analysis, bounded motion and horizon controls | Changes in light, walking, running, a moving horizon and low-light detail |
| People | Local face and body requests, tap selection, smooth tracking and temporary reacquisition | Voluntary subject, crossings, short occlusions and no jumps on release |
| Audio | Shared microphone, music mixing, selectable inputs, wind and optional voice processing | The synthetic mixing control was inconclusive. Listen with Apple Music and Spotify, USB-C and both Bluetooth routes |
| Resilience | Storage margins, thermal fallback, partial file recovery and uncertain-save handling | Simulator add-only and denied delivery passed. Verify actual Photos visibility, interruptions and low storage on an iPhone |
| Interface | Portrait stack, landscape split, PiP, focus, crop, level, zebra, histogram and meter | Gestures, readability and accessibility on a real phone |
| Takes and projects (unreleased, statically reviewed) | Projects, scenes, numbered takes, favorites, post-take review with shared trim, delete, share and save | Compile in Xcode, run the Core tests, then check dual playback sync, passthrough trim boundaries, Photos copies and deletion on an iPhone |
| Manual controls (unreleased, statically reviewed) | Tint, reset all, torch, front-camera mirror in saved files, held clipping warning, layout switch while recording | Mirror direction in H and V files, torch under heat, tint range and clip warning against a loud source |

## Next device gates

1. Build 9 passed one minute at 30, 50 and 60 FPS plus 5 and 15 minutes using HEVC + LT. The owner ended the run before the 30-minute step. Any future extended test needs a fresh decision by the owner. Prioritize a sideways start to measure native landscape detail, real battery drain and automatic Photos delivery.
2. The offline pattern test found smaller Proxy files with larger moving-edge and texture errors. Compare both codecs on the same real scenes and light changes. Require sustained throughput, synchronized AAC, file-size measurements and visual review before exposing a smaller 60 FPS profile. A synthetic benchmark alone cannot approve it.
3. Re-evaluate dual 4K60 only after both hardware channels sustain the full cadence. Check real sensor detail, crop direction, compression backlog, power, heat and Photos copy cost. Keep failed profiles unavailable.
4. Evaluate four movies from two cameras. Opening four encoders in memory is an initial check. A usable mode also needs two supported sensor formats, four compositions, four writers, shared sound and interruption recovery within the same device budget. Compare that with two masters and automatic local crops before committing to a design.
5. The short Apple Log trial confirmed both file tags. Verify actual color response against a reference chart and check the editing workflow. Keep SDR and Log results separate.

## Product boundaries

Keep capture local and free of advertising, subscriptions, watermarks and automatic posts. Preserve the installation identity, existing media and third-party notices. Do not include signing material or personal media in repository history, test reports or issues.

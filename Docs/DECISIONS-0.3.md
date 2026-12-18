# Daily Vlog 0.3 · Engineering decisions

## Baseline and scope

The installed 0.2.0 build 7 is c52a958. The new starting point is cf402c5, which retains its capture pipeline and adds the Daily Vlog name and MIT license. Keep the existing app identifier, target, storage keys, original credits and the two-writer limit. Compile on the local Mac. Keep source, local tests and camera data off remote services.

## Decisions before implementation

1. Preserve sensor zoom for lens selection. Give each output a separate crop and map touch, stills, preview and both Metal planes through one inverse transform. An aspect-fill crop can widen only by showing borders or changing lenses. Expose that boundary explicitly. Never count digital enlargement as optical detail.
2. Own the iOS audio session. Mix with other players by default, prefer A2DP playback over a headset microphone unless requested, and accept the current microphone PCM only. Avoid stopping takes for output-only changes. Test microphone processing on copies with original timestamps.
3. Pause the existing pair at a confirmed video boundary. Flush pending GPU and encoder work, trim audio to the common end, and remove one time interval from both video clocks and PCM. Concatenating files after capture would require additional storage and a second failure-prone save step.
4. Use system stabilization supported by each active format, continuous camera controls and optional bounded horizon correction. Sample image analysis independently at low frequency. Keep Vision observations transient and use tap selection without storing identities. Restrict expensive operations under pressure.
5. Keep automatic saving of two independent originals. Preserve an interrupted file even if unreadable. A profile change can require separate parts. Four simultaneous encoders require new hardware measurements. Evaluate two full sensor masters followed by local crops as an alternative.
6. Reuse 0.2.0 capability evidence only for unchanged encoder paths on the same install. Measure the revised pipeline on device before claiming sustained performance. Separate test-only temporary recordings from library, Photos and other applications.

## Motion, backpressure and audio constraints

- Measure smoothed acceleration locally in preview on compatible single-camera formats. Allow a stronger native mode for repeated jolts only before a take, with hysteresis. Keep the low-delay policy on fast, Log, Eco and MultiCam paths. Switching the capture connection mid-take risks dropped frames and discontinuous crops. Avoid a second synthetic warp that could fight the optical stabilizer.
- Use the existing three-slot rendering budget to retain real images during brief writer stalls. Retry readiness in order, never block the sample queue, and count overflow. Keep the independent VideoToolbox/ProRes LT path.
- Explicit Bluetooth microphone selection requests high-quality recording on iOS 26 with default mode and HFP fallback. Report the actual port flag. Without that selection, leave A2DP eligible and avoid enabling HFP. Route names and device identifiers are not logged.

## Validation policy

Use independent input and output time checks, actual compressed samples and codec labels. Report time, drops, source geometry, file size, peak pressure and available battery information for physical runs. A simulator cannot establish camera, microphone, lens, Bluetooth or thermal behavior on the target iPhone.

## Sensor time on build 9

Build 8 measured a 20.033 ms maximum frame interval in both 50 FPS files yet flagged a missing interval after one minute. At 60 FPS the files showed a 33.35 ms gap with one rejected pair and two missing intervals reported. Rounding elapsed time from a fixed origin to nominal ticks can skip a tick or repeat it when the real sensor clock straddles a rounding boundary.

Count steps from the difference between adjacent accepted input timestamps. Advance the shared frame index by the number of real intervals, including a genuine gap. Preserve sample timestamps, writer limits, the two-output cadence divisors and the independent file readback gate. Reject duplicates and implausibly short intervals without moving the last accepted time. Revalidate on the same hardware before drawing conclusions about sustained performance.

# PHOTERYN 0.8 device checklist

- Open Gate on both rear lenses. Check every guide in both orientations, switch from zoomed Photo and verify native zoom, capture and confirm full borders against a grid. Check manual and RAW paths separately.
- Compare full-frame on/off using a numbered frame around an angled crest. Check sharp middle, single edges, no dark wedges and consistent exposure.
- Repeat Studio at 4/8/12 with static dial, moving hand and warm/cool lighting. Check notes and saved originals. Confirm interruption, recovery and thermal fallback.
- Test Metal off and on with identical input fixtures where possible. Check reported backend, effective contributors, strip boundaries, orientation and memory in Instruments. Run the macOS merge tests on a Metal Mac if CI lacks a device. Measure end-to-end time separately from fusion.
- Compare saturated reds and gold against unenhanced originals. Check detail, clipping and halos with equal-size exports.


Use a standard iPhone 17. Record the build SHA, iOS version, lens, actual dimensions, lighting, thermal state and repeat count. These checks still require a device.

1. Launch in portrait, landscape left and landscape right. Verify the mark, native glass, Reduce Transparency fallback and legible shutter controls. Confirm grid coverage and tap placement. Rotate during a countdown. Check that backgrounding cancels the timer.
2. Check the level against a straight edge. Tilt each direction, rotate to landscape and aim straight down. Turn the guide off and check that motion sampling stops.
3. In Photo, compare Auto and Maximum in JPEG and HEIF on both rear lenses and the front. Inspect the completed Photos asset for deferred captures. Verify orientation and actual pixel dimensions. Record requests separately from outcomes.
4. Set ISO and shutter time under constant light, compare saved metadata and then reset via EV. Try RAW only where offered. Check flash, silent video, microphone authorization and playback after switching lenses.
5. Rest the phone on a support. Frame a fabric swatch, a grey patch and random printed characters. Capture a normal photo and a Studio photo ten times in alternating order. Compare noise at equal brightness and scale. Confirm the default pair of original JPEG and composite and repeat with Save first JPEG too disabled. Wave a hand through one corner and look for doubling. Reject invented characters or lost texture.
6. Use a sloped printed page in Macro. Compare Single, Focus Stack and Apple Camera at the same framing. Tap off centre, use the timer and inspect text in each corner. Check near and far text, fine edges and crop. Try cancelling, obscuring the lens and moving the subject. Verify first-frame fallback when merging fails. Test retry for incomplete captures.
7. Import an ordered focus series and a two-column mosaic. Export and reopen the PNG. Inspect colour profile, dimensions and tile boundaries. Check mismatched and oversized photos.
8. Switch between SDR and HDR where supported. Check the saved codec, dimensions, frame timestamps, 10-bit HLG tags, audio and colour on SDR and HDR displays. Return to Photo and verify a normal capture. Change WB and ISO independently and check that Auto AE leaves WB unchanged.
9. Test camera and Photos denial and restoration. Interrupt a save on a test device, relaunch and retry. Confirm successful imports disappear from pending storage. Check free space and thermal state during repeated stacks.

10. Check Gallery → Settings for 0.7 (Build 8). Capture a direct Macro Single with Detail on. Match the identifier in Gallery and Photos, compare original and result, and inspect each at full resolution in Photos. Swipe to remove local history and verify both Photos assets remain. Turn history off and verify new captures still save. Check a deferred shot with Detail off and restart to confirm preferences persist.
11. Compare a grey knit, white mesh, a printed grid and a reflective dial under fixed light on a support. Keep the angle, field of view, focus target and subject distance constant. Compare shadow brightness, white clipping, letter edges, straight lines and ringing against both the original and Apple Camera. Inspect displacement separately from defocus. Record single vs stack and requested vs delivered size. Log peak memory, free storage, time and thermal pressure during a full-resolution seven-plane stack and a ten-frame import. Check first-frame fallback with insufficient temporary storage.

12. Test continuous light at each supported level in Macro Single, Focus Stack, Studio, Photo and Video. Check the LED stays steady through a sweep, verify exposure settles and flash stays off. Test transitions to Gallery, front camera and background. Mark two distinct focus planes in both orders, confirm 5, 9 and 15 frames, test duplicate marks, then switch to Auto.

13. Compare Auto, a marked range, and the same range with Handheld Macro. Keep the watch stationary with diffuse light and frame the near bridge and recessed gears. Repeat on angled embroidery. Record elapsed time, requested endpoints, retained endpoints, match count, legibility at both depths and any double edges at 100%. Confirm Gallery flags partial merges. Compare the dark dial on bright fabric in Studio with Detail on and off. Check highlights, noise and haloing.
14. Verify the settings shortcut, mode strip, stack progress, focus marks, Gallery reports and shutter in both orientations at compact width and enlarged text sizes. Check the first capture after a tap and after returning from Settings.

Report capture-to-save delay, failures and artifacts alongside successful images. A passing build alone establishes no improvement in real-world image quality.

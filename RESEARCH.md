# Focus stacking on the standard iPhone 17

**Design decision.** Use the physical ultra-wide camera, keep the framing fixed and capture a short focus sweep with one tap. Measure the benefit by comparing near and far detail at the same crop. A sweep can extend depth of field. It cannot see beyond the captured field of view.

## Evidence and scope

I reviewed [MacroStack for iPhone](https://github.com/cherifbmz/macrostack/blob/ec0dfb059fff705bac9dae6e7b969383302197c5/README.md) at commit `ec0dfb059fff` and compared it with LUMA 0.2 (LumaAuto), the starting point for this revision. This was a source review. MacroStack's README reports a successful Release build and 37 automated checks for version 0.5.1. I did not rerun that build or verify camera performance on an iPhone 17.

I found no root LICENSE, LICENSE.md or LICENSE.txt at that commit and no explicit reuse grant in the README. This review describes design ideas. No MacroStack code or assets were imported.

## What the Swift code establishes

| Area | Verified behaviour in MacroStack | Implication for LUMA |
|---|---|---|
| Focus | [Sweep planning](https://github.com/cherifbmz/macrostack/blob/ec0dfb059fff705bac9dae6e7b969383302197c5/MacroStack/StackSettings.swift#L92-L117) includes the autofocus position and shoots it first. | LUMA 0.2 sorted a five-point grid by distance to focus. Near either lens limit, the closest point could miss the measured position. Test the exact first shot near both limits. |
| Capture | [Camera orchestration](https://github.com/cherifbmz/macrostack/blob/ec0dfb059fff705bac9dae6e7b969383302197c5/MacroStack/CameraModel.swift#L258-L325) saves each frame to disk, restores exposure and processes the files in a separate phase. | Keep capture short. Distinguish the time the phone must remain still from processing time. Test cancellation before saving. |
| Geometry | [Registration](https://github.com/cherifbmz/macrostack/blob/ec0dfb059fff705bac9dae6e7b969383302197c5/MacroStack/StackEngine.swift#L246-L281) tries a projective warp, then translation. [Warp validation](https://github.com/cherifbmz/macrostack/blob/ec0dfb059fff705bac9dae6e7b969383302197c5/MacroStack/ImageAlignment.swift) checks projected corners and overlap. | The 0.2 matcher allowed only translation. A small magnification change during focus can leave double edges near the corners. Reject poor overlap and compare all four corners. |
| Motion | [Fusion](https://github.com/cherifbmz/macrostack/blob/ec0dfb059fff705bac9dae6e7b969383302197c5/MacroStack/StackEngine.swift#L110-L174) handles repeated exposures at one focus separately from images at different focus positions. Burst mode picks a single frame. | Do not average across depths as a denoising step. Test a moving subject separately from a still scene. A best-frame fallback should be labelled as such. |
| Resolution | [Settings](https://github.com/cherifbmz/macrostack/blob/ec0dfb059fff705bac9dae6e7b969383302197c5/MacroStack/StackSettings.swift#L114-L117) and [resampling](https://github.com/cherifbmz/macrostack/blob/ec0dfb059fff705bac9dae6e7b969383302197c5/MacroStack/StackEngine.swift#L84-L91) limit the larger processing preset to 4,096 pixels on its long side. | A 4:3 image at that limit is about 12.6 MP before cropping. Record actual input and output dimensions. Avoid treating sensor resolution as output resolution. |

## First device checks

1. Fix the phone above an angled printed page under steady light. Compare a single frame and the automatic result at matching scale. Check that both ends of the page retain detail without double letters.
2. Repeat with a raised object on a textured surface. Inspect the outline for halos and the corners for misalignment. A global scale or translation cannot correct every change in perspective.
3. Capture a moving subject, a blank surface and a dim scene. Verify helpful failure messages or a clearly identified fallback. Cancel during capture and immediately try a second shot.
4. Record the iOS version, selected lens, frame dimensions, capture time, processing time and peak memory. Check that temporary images are cleaned up and only one finished photo is saved.

MacroStack's [synthetic test cases](https://github.com/cherifbmz/macrostack/blob/ec0dfb059fff705bac9dae6e7b969383302197c5/MacroStackTests/StackEngineTests.swift#L36-L188) suggest useful comparisons for alignment direction, detail recovery, motion and crop consistency. Those tests exercise its implementation only.


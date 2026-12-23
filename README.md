# PHOTERYN 0.8

Light. Preserved.

An iPhone camera for photographs, automatic stacking, imported image merges and video. The baseline device is the standard iPhone 17. Build with Xcode 26 or newer. The project and signing identifier retain their historic Luma names for upgrade compatibility.

## Build 9

Open Gate requests the largest eligible processed image on the selected physical rear lens at native zoom. Choose a guide beside the shutter. The guide never crops the original. Manual ISO/time uses speed priority and RAW uses the offered sensor format. These paths have their own resolution limits. Check Gallery for actual dimensions and reported exposure. A guide is an aid, not a guarantee of preview-to-still optical alignment.

Camera stacks preserve the reference canvas by default and feather the registered area into the original edges before development. Only the overlap benefits from fusion. Imported stacks retain the overlap crop. Studio supports 4, 8 or 12 fixed-focus exposures. Prefer 4 for motion. Longer bursts need more time and storage.

Metal fusion is opt-in under Settings. It runs the weighted accumulation in shared GPU buffers with FP32 sums, keeping 28 bytes per overlap pixel plus output, decoding and strip buffers. Input rendering still uses Core Image bitmaps. If resources or shader execution fail the CPU disk backend retries. Effective contributors is the spatial sample mean of squared weight sums divided by the sum of squared weights. It describes weight distribution, not measured noise reduction or focus coverage. Compare the backend and elapsed fusion time in the capture report. Retain the default CPU backend until device comparisons pass.

## Build 8 background

The viewfinder groups exposure controls, modes and the shutter separately. Tap the brand mark for Settings. Macro defaults to Quality. Handheld Macro requests Balanced to test the tradeoff between drift and processing quality. A marked sweep or a recently locked focus tap skips the autofocus restart. Focus, exposure and white balance still settle before capture.

Auto uses 0.04 lens-position increments. Five planes span 0.16 of normalized travel, seven span 0.24. These positions are device-specific. Dim light at 1/20 s or slower, ISO 1600 or above, low power or thermal pressure can shorten the sweep. Gallery reports successful stack matches and retained target range. Aligned frames can contribute differently across the image. A saved first frame alone means no composite was exported.

When a macro frame fails direct alignment, the nearest direct match on its side of the sweep can serve as a reference. A second low-frequency check against the anchor must agree. Macro uses a broader colour comparison and suppresses displaced edges at similar focus. Studio retains its tight motion check, with stronger shadow metering and local contrast when Detail is on. These settings still require real-device evaluation.

## Gallery and Settings

Tap Gallery next to the shutter. Switch between Gallery, Merge and Settings, or open Settings directly from the sliders menu. App version shows the installed release and build number. Gallery tracks new successful saves locally, including the mode, version, dimensions when available, and paired previews. It uses add-only Photos access. Swipe a row to remove its local record. Turning off history stops future recording. Deleting a file in Photos does not erase its local preview. Video and deferred captures have text records. Use Photos for full-resolution inspection.

Detail is on by default. A direct JPEG or HEIF capture saves both the untouched original and a developed 16-bit Display P3 SDR PNG. The processor measures shadow levels, lifts darker tones with a highlight roll-off and adjusts luminance detail in textured regions. Stacks apply the same finish after fusion. RAW and deferred proxies bypass development. Disable Detail to allow deferred delivery on compatible lenses. Switching this setting resets manual adjustments on a single-shot camera. Large PNGs take time and storage. Capture failures may leave just the original, so check the save message and Gallery.

## Viewfinder

On supported cameras the flashlight menu sets continuous light from 5% to the available maximum. Start low with reflective subjects. Mode and camera changes, opening the tools sheet and backgrounding turn it off. Set the light before focusing. Single-shot flash and continuous light are mutually exclusive.

Macro Focus Stack starts in Auto. To define a range, tap the first detail in the preview and wait for autofocus before pressing Mark A. Repeat at the other depth with Mark B. Choose 5, 9 or 15 planes in Range or Settings. The lens steps electronically between those positions while the phone stays fixed. A longer sweep needs a stable support and a still subject. Select Auto to clear both marks.

The upper capsule selects format and resolution. The sliders menu contains a grid, a motion-based horizon level, supported timer and flash controls, and Retry save when a capture is pending. The level hides at steep roll angles or with the phone facing straight up or down. Tap the preview to focus. Select a measurement in the control strip to adjust it. A timed capture can be stopped by pressing the shutter again.

| Mode | Operation |
| --- | --- |
| Photo | Auto requests maximum detail in bright light at 1/120 s or faster, ISO 250 or lower and flash off. Balanced prefers an intermediate resolution when possible. Maximum is the default and requests the largest eligible dimensions. HEIF is preferred on first launch. The menu reports the last direct photo's pixel dimensions. A deferred capture finishes in Photos. |
| Studio | Hold still and press once. The main camera captures four same-focus exposures, or three under constrained conditions. Matching areas are averaged in linear light. Disagreement reduces the contribution of other frames. |
| Macro | Single opens on the autofocus Ultra Wide. Tap to focus and use the timer. For static subjects with several depths, select Focus Stack and tap the detail to preserve. The lens sweeps electronically through three, five or seven planes. |
| Video | Tap the format summary to choose supported SDR or HLG profiles, resolution, frame rate and codec. Auto prefers HEVC. Changing profile resets manual controls. Check for the silent indicator and verify saved tracks on the phone. |

Changing ISO or time selects manual exposure with speed priority and flash disabled. Selecting EV returns to auto exposure. RAW availability depends on the active physical lens. Maximum is a request ceiling. This version does not offer dual-camera fusion, super-resolution or a claim of medium-format equivalence.

The local Auto button releases only the selected setting, with ISO and shutter coupled as Auto AE. Full Auto resets manual adjustments and zoom while preserving the physical camera and output format. Macro Single and Photo use the normal processed or supported RAW path. Choosing a stack changes to an automatic exposure and focus workflow.

## Files and recovery

Studio and Macro Focus Stack request quality-prioritized JPEGs at the largest eligible immediate dimensions. Aligned frames are cropped to common coverage. The 16-bit Display P3 PNG is an SDR processing output. Its bit depth does not change the precision of the source or imply HDR. Fast movement, parallax, clipped channels and moving reflections can still cause artifacts. Inspect small text, texture and transitions against a single shot.

For imported frames, open Gallery → Merge. Select matching photos in order for a focus stack or overlapping grid, then export the resulting PNG before closing. Focus stacks decode one frame at a time and use temporary storage for strip accumulators and a mapped pixel file. The old 9-image, 52 MP input, 100 MP stack and 110 MP mosaic caps are removed. Allow roughly 32 bytes per aligned pixel for Studio scratch and result files together, plus the sources and exported file. iOS, free storage, thermal state, decoding, format and Core Image limits still apply. A mosaic still references all its inputs. The app processes images locally.

A pending camera save is staged in private application storage when space permits. Use Retry save promptly after granting Photos access. iOS may expire the resources behind a deferred proxy. Save first JPEG too is on by default. It saves the autofocus reference alongside the composite. If merging fails after acquisition, the app tries to save that reference alone. Other frames are temporary. A crash between import and cleanup can leave a duplicate pending. Do not uninstall with pending captures.

## Validation

See [build guide](BUILD.md) and [device checklist](DEVICE.md). The original logo is in [Design](Design/PHOTERYN.svg).

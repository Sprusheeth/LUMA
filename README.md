# PHOTERYN 0.5

Light. Preserved.

An iPhone camera for photographs, automatic stacking, imported image merges and video. The baseline device is the standard iPhone 17. Build with Xcode 26 or newer. The project and signing identifier retain their historic Luma names for upgrade compatibility.

## Viewfinder

The upper capsule selects format and resolution. The sliders menu contains a grid, a motion-based horizon level, supported timer and flash controls, and Retry save when a capture is pending. The level hides at steep roll angles or with the phone facing straight up or down. Tap the preview to focus. Select a measurement in the control strip to adjust it. A timed capture can be stopped by pressing the shutter again.

| Mode | Operation |
| --- | --- |
| Photo | Auto requests maximum detail in bright light at 1/120 s or faster, ISO 250 or lower and flash off. Balanced prefers an intermediate resolution when possible. Maximum requests the largest eligible dimensions. HEIF is preferred on first launch. The menu reports the last direct photo's pixel dimensions. A deferred capture finishes in Photos. |
| Studio | Hold still and press once. The main camera captures four same-focus exposures, or three under constrained conditions. Matching areas are averaged in linear light. Disagreement reduces the contribution of other frames. |
| Macro | Single opens on the autofocus Ultra Wide. Tap to focus and use the timer. For static subjects with several depths, select Focus Stack and tap the detail to preserve. The lens sweeps electronically through three, five or seven planes. |
| Video | Tap the format summary to choose supported SDR or HLG profiles, resolution, frame rate and codec. Auto prefers HEVC. Changing profile resets manual controls. Check for the silent indicator and verify saved tracks on the phone. |

Changing ISO or time selects manual exposure with speed priority and flash disabled. Selecting EV returns to auto exposure. RAW availability depends on the active physical lens. Maximum is a request ceiling. This version does not offer dual-camera fusion, super-resolution or a claim of medium-format equivalence.

The local Auto button releases only the selected setting, with ISO and shutter coupled as Auto AE. Full Auto resets manual adjustments and zoom while preserving the physical camera and output format. Macro Single and Photo use the normal processed or supported RAW path. Choosing a stack changes to an automatic exposure and focus workflow.

## Files and recovery

Studio and Macro Focus Stack use JPEG inputs near 12 MP per frame where supported. Aligned frames are cropped to common coverage. The 16-bit Display P3 PNG is an SDR processing output. Its bit depth does not change the precision of the source or imply HDR. Fast movement, parallax, clipped channels and moving reflections can still cause artifacts. Inspect small text, texture and transitions against a single shot.

For imported frames, open Merge. Select matching photos in order for a focus stack or overlapping grid, then export the resulting PNG before closing. Focus stacks accept at most 100 million input pixels in total. The app processes images locally.

A pending camera save is staged in private application storage when space permits. Use Retry save promptly after granting Photos access. iOS may expire the resources behind a deferred proxy. Save first JPEG too is on by default. It saves the autofocus reference alongside the composite. If merging fails after acquisition, the app tries to save that reference alone. Other frames are temporary. A crash between import and cleanup can leave a duplicate pending. Do not uninstall with pending captures.

## Validation

See [build guide](BUILD.md) and [device checklist](DEVICE.md). The original logo is in [Design](Design/PHOTERYN.svg).

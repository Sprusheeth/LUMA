# PHOTERYN 0.4

Light. Preserved.

An iPhone camera for photographs, automatic stacking, imported image merges and video. The baseline device is the standard iPhone 17. Build with Xcode 26 or newer. The project and signing identifier retain their historic Luma names for upgrade compatibility.

## Viewfinder

The upper capsule selects format and resolution. The sliders menu contains a grid, a motion-based horizon level, supported timer and flash controls, and Retry save when a capture is pending. The level hides at steep roll angles or with the phone facing straight up or down. Tap the preview to focus. Select a measurement in the control strip to adjust it. A timed capture can be stopped by pressing the shutter again.

| Mode | Operation |
| --- | --- |
| Photo | Choose Auto for an intermediate resolution where available or Maximum for the largest advertised dimensions. The menu reports the last direct photo's pixel dimensions. A deferred capture finishes in Photos. |
| Studio | Hold still and press once. The main camera captures four same-focus exposures, or three under constrained conditions. Matching areas are averaged in linear light. Disagreement reduces the contribution of other frames. |
| Macro | Center a textured subject under steady light. The Ultra Wide changes focus electronically for three, five or seven shots. Hold the camera still until blending begins. |
| Video | Records with the active lens, requesting 4K if available. Check the format indicator for silent capture when the microphone is unavailable. |

Changing ISO or time selects manual exposure with speed priority and flash disabled. Selecting EV returns to auto exposure. RAW availability depends on the active physical lens. Maximum is a request ceiling. This version does not offer dual-camera fusion, super-resolution or a claim of medium-format equivalence.

## Files and recovery

Studio and Macro use JPEG inputs near 12 MP per frame where supported. Aligned frames are cropped to common coverage. The 16-bit Display P3 PNG is an SDR processing output. Its bit depth does not change the precision of the source or imply HDR. Fast movement, parallax, clipped channels and moving reflections can still cause artifacts. Inspect small text, texture and transitions against a single shot.

For imported frames, open Merge. Select matching photos in order for a focus stack or overlapping grid, then export the resulting PNG before closing. Focus stacks accept at most 100 million input pixels in total. The app processes images locally.

A pending camera save is staged in private application storage when space permits. Use Retry save promptly after granting Photos access. iOS may expire the resources behind a deferred proxy. The autofocus JPEG is retained through a stack failure and removed after successful composite import or explicit cancellation. Successful composites do not include a permanent archive of the originals. A crash between import and cleanup can leave a duplicate pending. Do not uninstall with pending captures.

## Validation

See [build guide](BUILD.md) and [device checklist](DEVICE.md). The original logo is in [Design](Design/PHOTERYN.svg).

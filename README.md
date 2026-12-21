# LUMA 0.3 · iPhone 17

A portrait camera prototype built with SwiftUI, AVFoundation, Core Image and JavaScriptCore. One press in **Auto Macro** captures multiple focus distances from the same position. No manual frame selection or movement is required.

## First exposure

1. Choose Auto Macro, center a textured still subject in bright, steady light and keep the phone in place. For the first test, use a printed page on a slope.
2. Tap the shutter once. Give the camera permission to add photos. Keep still until blending starts. Tap Cancel during capture to abandon the sequence.
3. Check the saved PNG in Photos. Compare the near and far letters with a single ultra-wide photo at the same scale. Look for duplicated edges or halos. See RESEARCH.md for additional checks.

The rear ultra-wide must support custom focus. The first exposure uses the exact autofocus position. The planner requests three exposures in low light or resource-constrained conditions, seven for a fast exposure at low ISO if the images fit the processing limit, and five otherwise. These thresholds and the normalized focus steps are initial engineering choices that still require iPhone calibration. The camera requests the supported JPEG size closest to 12 MP, with a 16 MP per-frame ceiling. The stack is limited to 100 MP of total source pixels. Output uses the common crop, so its dimensions can be smaller than an individual shot.

The alignment stage matches each shot to the first, allowing small shifts and changes in magnification during focusing. It rejects unreliable matches. The blending stage measures local detail and combines aligned pixels in linear light, one strip at a time. This extends depth of field. It does not enlarge the scene or provide super-resolution. Rotation, moving objects, perspective changes, and low-texture scenes can spoil a stack.

## Other modes

Photo supports tap focus, manual exposure, focus, zoom, white balance, timer, flash and image formats where the physical lens supports them. Video requests 4K where possible, with optional microphone access. Merge Lab can stack 2–9 matching photos from the picker or assemble a separately photographed mosaic. Mosaic requires complete rows in reading order and 25–40% overlap. Export the PNG before leaving Merge Lab.

## Build and test

See BUILD.md. The Windows-compatible tests check geometry and project structure. Swift and Apple frameworks require Apple tools. This package is a source preview with no claim of a successful Xcode build or measured device results.



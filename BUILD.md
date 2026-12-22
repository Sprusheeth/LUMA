# PHOTERYN build guide

## Run checks on Windows or macOS

From the repository root with Node 20 or newer run the following commands.

    node test.cjs
    node alignment.test.cjs
    node verify.cjs

## Cloud build

The PHOTERYN iPhone build runs on manual dispatch or when a push to main includes [build-ios] in the head commit message. It runs the Node checks, focus planner and native synthetic image tests, then compiles an unsigned arm64 app with Xcode. The application display name is PHOTERYN. The Xcode project, scheme and executable are still named Luma.

Download PHOTERYN-iPhone-unsigned from the successful Actions run within seven days. Unzip the artifact and compare the following hash with the summary.

    Get-FileHash .\PHOTERYN-unsigned.ipa -Algorithm SHA256

The IPA needs signing before installation. Use the same signing identity and bundle ID as the previous installation to attempt an in-place upgrade. Preserve any pending captures first. No signing keys or Apple account credentials belong in this repository.

## Mac and iPhone

Open Luma.xcodeproj with Xcode 26 or newer. Choose the Luma scheme, select your team under Signing & Capabilities, and use a provisioned identifier. Connect the unlocked phone, trust the Mac, enable Developer Mode if prompted and run on the device. Follow [the checklist](DEVICE.md).

# LUMA build guide

## Windows checks

Open a terminal in the directory containing Luma.xcodeproj. Run with Node 20 or later.

    node test.cjs
    node alignment.test.cjs
    node verify.cjs

## Optional cloud build

Use a private repository if you want an online build. Put the **contents** of this folder on the default branch, including .github/workflows/ios.yml, the top-level .cjs files, Source, Tests and Luma.xcodeproj. Keep the nested directories intact. No Apple credentials or signing certificates belong in this repository.

Check your Actions usage allowance before starting a macOS job. Select Actions → Luma iPhone build → Run workflow. The build job runs on manual dispatch or when a push to main has [build-ios] in its head commit message. Other pushes skip the job. It executes the checks above, compiles the focus planner tests and synthetic Core Image merge tests on macOS, and attempts an unsigned device build. The job prefers Xcode 26.3 and falls back to the default Xcode on the macOS runner.

After a successful run, download Luma-iPhone-unsigned within seven days. Unzip the artifact, then compare the PowerShell result below with the run summary.

    Get-FileHash .\Luma-unsigned.ipa -Algorithm SHA256

The IPA is unsigned and cannot be installed directly. This workflow does not send it to TestFlight or the App Store.

## Run with a Mac and an iPhone

Open Luma.xcodeproj in Xcode. Choose your team under Signing & Capabilities and use a unique bundle identifier. Connect the unlocked phone, trust the Mac, enable Developer Mode if prompted, choose the iPhone as the destination and press Command-R. Use the actual phone for manual focus, memory, camera and image quality checks.

[GitHub manual workflows](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/manually-run-a-workflow) · [Xcode device support](https://developer.apple.com/xcode/system-requirements/)


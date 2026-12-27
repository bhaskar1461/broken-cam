# BrokenCam

A lightweight SwiftUI prank app that looks like a camera interface with a completely black, unresponsive viewfinder. It never accesses the real camera, never requests camera permission, and shows no error text.

## Build IPA with GitHub Actions
Every push to `main` runs `.github/workflows/build-ipa.yml` on `macos-latest` and publishes `BrokenCam.ipa` as both a workflow artifact and the `latest` GitHub pre-release.

## Install with Sideloadly
1. Download `BrokenCam.ipa` from **Releases -> latest**.
2. Drag `BrokenCam.ipa` into **Sideloadly**, enter your Apple ID, and click **Start**.
3. Trust the developer profile in **Settings -> General -> VPN & Device Management**.

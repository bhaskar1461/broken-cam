# BrokenCam

An authentic-looking SwiftUI camera prank app where **the back camera always stays pure black and unresponsive**, while **everything else works normally**:
- Live **selfie (front) camera** preview, photo capture (saves to Photos), and video recording with elapsed timer
- Interactive **mode carousel** (`TIME-LAPSE`, `SLO-MO`, `CINEMATIC`, `VIDEO`, `PHOTO`, `PORTRAIT`, `PANO`) with swipe navigation and centered active label
- Working **options drawer** (Flash, Aspect Ratio `4:3 / 16:9 / 1:1`, Self-Timer `Off / 3s / 10s`), zoom pill highlights, **Panorama** guide bar, **Portrait** lighting badge, **Cinematic** `f 2.8` badge, and **latest photo thumbnail** viewer
- Launches directly onto the dead black **back camera** with zero error text

## Build IPA with GitHub Actions
Every push to `main` runs `.github/workflows/build-ipa.yml` on `macos-latest` and publishes `BrokenCam.ipa` to both workflow artifacts and the `latest` pre-release.

## Install with Sideloadly
1. Download `BrokenCam.ipa` from **Releases -> latest**.
2. Drag `BrokenCam.ipa` into **Sideloadly**, enter your Apple ID, and click **Start**.
3. Trust the developer profile in **Settings -> General -> VPN & Device Management**.

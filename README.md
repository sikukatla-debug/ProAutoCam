<p align="center">
  <img src="docs/images/app-icon.png" alt="ProAutoCam App Icon" width="120" />
</p>

<h1 align="center">ProAutoCam</h1>

<p align="center">
  <strong>Zero-effort, one-click AI camera for iPhone 14 Pro (iOS 17+)</strong><br/>
  Swift 5.9+ · SwiftUI · AVFoundation · Apple Vision · CoreMotion · Core Image · Photos
</p>

---

## Why ProAutoCam? Normal Camera Effort vs. Zero-Effort Auto

Most mobile camera apps force an uncomfortable trade-off: either accept **blurry action shots, washed-out skies, and noisy night photos** in stock auto mode, or wrestle with **manual ISO, shutter speed, focus, and EV sliders** while the moment disappears.

**ProAutoCam solves that completely.** Open the app, frame your shot, and tap once. An on-device Vision + CoreMotion scene engine runs continuously at ~4.5 FPS, configures the iPhone 14 Pro's `builtInTripleCamera` hardware like a working pro, and applies subtle Core Image finishing before saving full-resolution **HEIF** photos directly to your Camera Roll.

<p align="center">
  <img src="docs/images/normal-vs-proautocam.png" alt="Normal Manual Camera vs ProAutoCam Comparison" width="100%" />
</p>

| Photography Challenge | Normal / Manual Camera | ProAutoCam (Zero-Effort One-Click) |
| :--- | :--- | :--- |
| **Fast-moving kids, pets, vehicles** | Slow default shutter causes motion blur—or requires manually dialing `1/500s` & ISO | Detects motion/animals automatically, boosts shutter to **≥ 1/500s**, fires a **3-frame burst**, and auto-saves only the **sharpest frame** |
| **Bright skies, smog & haze** | Blown-out sky highlights or flat hazy contrast unless you dial `-EV` and edit later | Applies **-0.4 EV** highlight protection live + subtle Core Image **dehaze S-curve** post-capture |
| **Night cityscapes & stars** | Noisy, shaky frames unless you manually set long shutter on a tripod | Detects low physical lux (< 18 lux), senses **braced/tripod stability via CoreMotion** for longer exposure, and applies luminance denoise |
| **Close-up macro vs. zoom** | Blurry digital zoom or hunting focus on close objects | Auto-switches to **0.5x Ultra Wide macro** at close focus; restricts pills strictly to optical **0.5x / 1x / 2x / 3x** |
| **Tilted horizons** | Crooked photos that require cropping later | Live **3×3 grid** + center **horizon level** that snaps **yellow** with haptic feedback within `±1.2°` |

---

## Visual Tour

### 1. Live Viewfinder (Once Opened)
Zero manual ISO/shutter sliders—just a full-screen preview, subtle 3×3 grid, auto-leveling horizon line, live AI mode pill, optical zoom pills, thumbnail preview, shutter button, and flip toggle:

<p align="center">
  <img src="docs/images/app-ui-live.png" alt="ProAutoCam Live Viewfinder on iPhone 14 Pro" width="320" />
</p>

### 2. Automatic Best-Shot Selection (`Action Freeze`)
When `SceneAnalyzer` detects fast motion or pets, tapping the shutter triggers a rapid 3-frame burst. `PhotoEnhancer` scores every frame's edge energy using a **3×3 Laplacian convolution variance metric** on GPU and saves only the sharpest frame—keeping your Camera Roll clutter-free:

<p align="center">
  <img src="docs/images/burst-sharpness-selection.png" alt="Automatic 3-Frame Burst Sharpness Selection" width="100%" />
</p>

---

## Architecture & Repository Layout

```text
ProAutoCam/
├── ProAutoCam.xcodeproj/
│   ├── project.pbxproj                      # App + ProAutoCamTests targets (iOS 17.0+, Swift 5.9)
│   └── xcshareddata/xcschemes/
│       └── ProAutoCam.xcscheme              # Shared build & test scheme
├── ProAutoCam/
│   ├── ProAutoCamApp.swift                  # @main SwiftUI app entry point
│   ├── CameraManager.swift                  # AVFoundation triple-camera session, optical zoom, interruption/thermal handling & burst capture
│   ├── SceneAnalyzer.swift                  # Vision + CoreMotion real-time ~4.5 FPS scene, motion, lux & stability engine
│   ├── PhotoEnhancer.swift                  # Reusable Metal Display P3 CIContext, Laplacian sharpness selector, auto-enhance & HEIF Photos saving
│   ├── CameraView.swift                     # Minimal SwiftUI viewfinder, 3x3 grid, yellow horizon level, AI badge & shutter bar
│   ├── Info.plist                           # Camera, Photos (add-only), and Motion permission descriptions
│   └── Assets.xcassets/                     # AppIcon (1024x1024) & AccentColor
├── ProAutoCamTests/
│   ├── SceneAnalyzerTests.swift             # Lux calculation, mode priority & anti-flicker hysteresis tests
│   ├── PhotoEnhancerTests.swift             # Laplacian sharpness burst selection & Core Image pipeline tests
│   └── OpticalZoomMappingTests.swift        # iPhone 14 Pro triple-camera optical zoom mapping tests
├── scripts/
│   ├── setup_and_deploy.sh                  # Automated macOS Xcode build & iPhone USB deploy script
│   ├── run_tests.sh                         # Automated iOS Simulator XCTest runner
│   └── check_project.sh                     # Cross-platform project & config integrity check
├── docs/images/                             # App icon, live UI simulation, comparison & burst selection visuals
├── .github/workflows/ios-ci.yml             # GitHub Actions macOS-14 build & unit test CI
└── README.md
```

### Intelligent Scene Engine Modes

| AI Mode Badge | Detection Signals | Pre-Capture Hardware Tuning | Post-Capture Core Image Pipeline |
| :--- | :--- | :--- | :--- |
| **Portrait Auto** | `VNDetectFaceRectanglesRequest` (rear or front TrueDepth) | Continuous AF & AE locked on primary face; natural skin-tone AWB | Auto-enhance + red-eye check, gentle shadow fill, soft sharpening |
| **Action Freeze** | `VNRecognizeAnimalsRequest` or fast frame-difference luma motion | Custom fast shutter ($\ge 1/500\text{s}$ where light permits) + **3-frame burst** | **Laplacian variance** sharpest-frame selection + light denoise |
| **Night Mode** | Physical EV100/lux $< 18$ lux or night-sky Vision cues | Clean low-light exposure; **CoreMotion braced/tripod detection** enables up to $0.5\text{s}$ long exposure | Luminance noise reduction (`CINoiseReduction`) + city-light highlight protection |
| **Macro** | Near focus (`lensPosition < 0.16`) on rear camera | Auto-switches to Ultra Wide (`0.5x` / `videoZoomFactor 1.0`) for 2 cm close focus | Crisp micro-detail sharpening + balanced shadow recovery |
| **Haze Clear** | Bright sky or low-contrast haze (`VNClassifyImageRequest` + luma stats) | `-0.4 EV` exposure target bias to protect sky highlights | Highlight recovery + subtle dehaze S-curve (`CIToneCurve`) + clarity |
| **Smart Auto** | Default balanced scene | Continuous AF/AE/AWB at `0.0 EV` on `1x` Main Wide | Subtle auto-adjustment, highlight/shadow polish, light sharpening |

### Production Hardening
- **Thread Safety**: Strict serial `sessionQueue` for all `AVCaptureSession`/`AVCaptureDevice` mutations, dedicated `sceneAnalyzer` queue with frame-drop gating, and `@MainActor`-isolated UI state.
- **Zero `CMSampleBuffer` Retention**: Only `CVPixelBuffer` is read during throttled analysis ticks.
- **Memory & Thermal Safety**: Single reusable Metal-backed Display P3 `CIContext` (`cacheIntermediates: false`) + `ProcessInfo.thermalStateDidChangeNotification` cadence throttling.
- **Graceful Interruption Recovery**: Automatic pause/resume on phone calls, Control Center, and `mediaServicesWereReset` runtime errors.

---

## Quick Deployment to Your iPhone 14 Pro

### Option A — Automated Script (macOS + Xcode 15+)
```bash
git clone https://github.com/sikukatla-debug/ProAutoCam.git
cd ProAutoCam

# Verify project integrity
bash scripts/check_project.sh

# Run all unit tests on iOS Simulator
bash scripts/run_tests.sh

# Detect your connected iPhone 14 Pro and deploy (or open in Xcode)
bash scripts/setup_and_deploy.sh
```
For direct headless CLI deployment to a connected iPhone:
```bash
bash scripts/setup_and_deploy.sh \
  --team-id YOUR_APPLE_TEAM_ID \
  --bundle-id com.yourname.ProAutoCam \
  --device-id YOUR_IPHONE_UDID
```

### Option B — Step-by-Step in Xcode (Free Apple ID / Personal Team)
1. **Open the Project:** Double-click `ProAutoCam.xcodeproj` on a Mac with **Xcode 15+**.
2. **Configure Free Signing:**
   - Click **ProAutoCam** (blue project icon) -> **ProAutoCam target** -> **Signing & Capabilities**.
   - Check **Automatically manage signing** and select your **Personal Team** (any free Apple ID—no \$99 membership needed).
   - Set **Bundle Identifier** to a unique value, e.g. `com.<yourname>.ProAutoCam`.
3. **Connect iPhone 14 Pro via USB:**
   - Enable Developer Mode once on iPhone: **Settings -> Privacy & Security -> Developer Mode -> ON**.
   - Select your **iPhone 14 Pro** in Xcode's destination bar and press **Cmd + R**.
4. **Trust Developer Certificate:**
   - On iPhone: **Settings -> General -> VPN & Device Management -> Your Apple ID -> Trust**.
   - Launch **ProAutoCam** and grant **Camera**, **Motion**, and **Photos** access.

*(Free Personal Team signatures expire every 7 days—reconnect to Xcode and press **Cmd + R** to renew; all saved photos remain safe in your Camera Roll.)*

---

## Running Sample Unit Tests & Tuning Thresholds

### Automated Unit Tests (`ProAutoCamTests`)
Press **Cmd + U** in Xcode or run `bash scripts/run_tests.sh` to verify:
- `SceneAnalyzerTests`: Physical EV100/lux math, all 6 scene mode priorities, and anti-flicker hysteresis.
- `PhotoEnhancerTests`: Synthetic sharp vs. Gaussian-blurred Laplacian variance burst selection, Display P3 pipeline extent preservation across all 6 modes, and error handling.
- `OpticalZoomMappingTests`: iPhone 14 Pro `[2.0, 6.0]` switchover mapping and dual-wide fallback without digital zoom.

### Tuning Scene Thresholds
Adjust all detection thresholds in `SceneAnalyzerThresholds` at the top of `ProAutoCam/SceneAnalyzer.swift`:
- `nightModeLuxThreshold` (`18.0`): Increase to `30.0` for earlier indoor Night Mode activation.
- `motionThreshold` (`0.065`): Lower to `0.045` for more sensitive Action Freeze; raise to `0.09` if hand shake triggers it too easily.
- `macroLensPositionThreshold` (`0.16`): Tune between `0.12` and `0.22` for your preferred auto-Macro distance.
- `horizonLevelToleranceDegrees` (`1.2`): Tighten to `0.8` for stricter architectural leveling.

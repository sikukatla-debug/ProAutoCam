# ProAutoCam

**Zero-effort, one-click intelligent iOS camera app** built with Swift 5.9+, SwiftUI, AVFoundation, Apple Vision, CoreMotion, and Core Image—specifically engineered and tuned for the **iPhone 14 Pro (iOS 17+)**.

Open the app, point, and tap the shutter. ProAutoCam continuously analyzes the live scene at ~4.5 FPS, configures the triple-camera system (`builtInTripleCamera` / TrueDepth), exposure, shutter speed, focus, and white balance automatically, and applies subtle photographer-grade Core Image post-processing before saving full-resolution **HEIF** photos to your Camera Roll.

---

## Architecture & Project Structure

```text
ProAutoCam/
├── ProAutoCam.xcodeproj/
│   └── project.pbxproj              # Xcode 15+ project (iOS 17.0+, Swift 5.9, Automatic Signing)
├── ProAutoCam/
│   ├── ProAutoCamApp.swift          # @main SwiftUI app entry point
│   ├── CameraManager.swift          # AVFoundation triple-camera session, optical zoom, auto hardware control & burst capture
│   ├── SceneAnalyzer.swift          # Vision + CoreMotion real-time 4–5 FPS scene, motion, lux & stability engine
│   ├── PhotoEnhancer.swift          # Metal-backed Core Image auto-enhance, dehaze, denoise, Laplacian sharpness selection & HEIF saving
│   ├── CameraView.swift             # Minimal SwiftUI viewfinder, 3x3 grid, horizon level, AI badge & shutter bar
│   ├── Info.plist                   # Camera, Photos (add-only), and Motion permission descriptions
│   └── Assets.xcassets/             # AppIcon & AccentColor asset catalog
├── .gitignore
└── README.md
```

### How the Intelligent Scene Engine Works

| AI Mode Badge | Detection Signals | Pre-Capture Hardware Tuning | Post-Capture Core Image Pipeline |
| :--- | :--- | :--- | :--- |
| **Portrait Auto** | `VNDetectFaceRectanglesRequest` (rear or front TrueDepth) | Continuous AF & AE locked on primary face; natural skin-tone AWB | Auto-enhance + red-eye check, gentle shadow fill, soft sharpening |
| **Action Freeze** | `VNRecognizeAnimalsRequest` or fast frame-difference luma motion | Custom fast shutter ($\ge 1/500\text{s}$ when light allows) + **3-frame burst** | **Laplacian variance** sharpest-frame selection + light denoise |
| **Night Mode** | Physical EV100/lux $< 18$ lux or night-sky Vision cues | Clean low-light exposure; if CoreMotion detects **braced/tripod stability**, enables up to $0.5\text{s}$ long exposure | Luminance noise reduction (`CINoiseReduction`) + highlight protection for city lights |
| **Macro** | Near focus (`lensPosition < 0.16`) on rear camera | Auto-switches to Ultra Wide (`0.5x` / `videoZoomFactor 1.0`) for 2 cm close focus | Crisp micro-detail sharpening + balanced shadow recovery |
| **Haze Clear** | Bright sky or low-contrast outdoor haze (`VNClassifyImageRequest` + luma stats) | `-0.4 EV` exposure target bias to protect sky highlights | Highlight recovery + subtle dehaze S-curve (`CIToneCurve`) + clarity |
| **Smart Auto** | Default balanced scene | Continuous AF/AE/AWB at `0.0 EV` on `1x` Main Wide | Subtle auto-adjustment, highlight/shadow polish, light sharpening |

### Thread Safety & Memory Management
- **Dedicated Serial Queues**: All `AVCaptureSession` and `AVCaptureDevice` mutations run exclusively on `com.proautocam.sessionQueue`. Vision and luma analysis run on `com.proautocam.sceneAnalyzer` with a frame-drop gate (`isAnalyzingFrame`) so late frames never pile up.
- **Zero `CMSampleBuffer` Retention**: Only the `CVPixelBuffer` is accessed for the throttled 4–5 FPS analysis tick; `CMSampleBuffer` is never retained across asynchronous boundaries.
- **Single Reusable `CIContext`**: `PhotoEnhancer` initializes one Metal-backed Display P3 `CIContext` with `.cacheIntermediates: false` to keep memory flat across repeated captures.
- **MainActor UI Updates**: All `@Published` properties driving `CameraView` are strictly `@MainActor`-isolated.

---

## Step-by-Step Deployment Guide (Xcode on Mac -> iPhone 14 Pro)

### 1. Prerequisites
- A **Mac** running macOS Sonoma (14.0+) or newer with **Xcode 15.0+** installed (from the Mac App Store).
- An **iPhone 14 Pro** (or any iPhone running **iOS 17.0+**).
- A **USB-C to Lightning** (or USB-A to Lightning) cable.
- Any **free Apple ID** (no paid \$99 Apple Developer Program membership required for personal device deployment).

### 2. Open the Project in Xcode
1. Clone this repository on your Mac:
   ```bash
   git clone https://github.com/sikukatla-debug/ProAutoCam.git
   cd ProAutoCam
   ```
2. Double-click `ProAutoCam.xcodeproj` (or run `open ProAutoCam.xcodeproj` in Terminal).

> **Alternative (New Project Import):** If you ever prefer creating a fresh Xcode project from scratch, choose **File -> New -> Project -> iOS -> App** (Interface: SwiftUI, Language: Swift, Minimum Deployments: iOS 17.0), replace the generated files with the 5 Swift files and `Info.plist` from `ProAutoCam/`, and ensure `Info.plist` is set under **Build Settings -> Info.plist File**.

### 3. Configure Free Apple ID Signing (Personal Team)
1. In Xcode's left Project Navigator, click the top-level **ProAutoCam** project icon.
2. Select the **ProAutoCam** target, then open the **Signing & Capabilities** tab.
3. Check **Automatically manage signing**.
4. In the **Team** dropdown, select your **Personal Team** (if not listed, click **Add an Account...** and sign in with your Apple ID).
5. Change **Bundle Identifier** to something globally unique, such as:
   ```text
   com.<yourname>.ProAutoCam
   ```
   *(Xcode requires a unique bundle ID to generate a free provisioning profile.)*

### 4. Connect Your iPhone 14 Pro & Enable Developer Mode
1. Connect your iPhone 14 Pro to your Mac via USB and tap **Trust** on the iPhone if prompted.
2. On your iPhone, enable **Developer Mode** (required once on iOS 16+):
   - Open **Settings -> Privacy & Security -> Developer Mode** -> toggle **ON** and restart the iPhone when prompted.
3. In Xcode's top toolbar, click the device destination selector (next to the Play button) and select your **iPhone 14 Pro**.
4. Press **Cmd + R** (or click the **Play** button) to build and install ProAutoCam onto your iPhone.

### 5. Trust the Developer Certificate on iPhone
The first time you launch a free-signed app, iOS will show *"Untrusted Developer"*:
1. On your iPhone, open **Settings -> General -> VPN & Device Management**.
2. Under **Developer App**, tap your Apple ID email.
3. Tap **Trust "<Your Apple ID>"** and confirm **Trust**.
4. Return to the Home Screen and open **ProAutoCam**. Grant **Camera**, **Motion**, and **Photos** permissions when prompted.

> **Note on Free Personal Team Signing:** Apps signed with a free Apple ID expire after **7 days**. To renew, simply reconnect your iPhone to Xcode and press **Cmd + R** again—your saved photos remain safely in your Camera Roll.

---

## Testing Each Scene Mode & Tuning Thresholds

### How to Test Every AI Mode
1. **Smart Auto:** Point at a well-lit indoor or outdoor static scene. Verify the top pill reads **Smart Auto** and test the `0.5x`, `1x`, `2x`, and `3x` optical pills.
2. **Portrait Auto:** Point at a person (or tap the flip button for the front TrueDepth camera). Verify the pill switches to **Portrait Auto** and focus/exposure track the face.
3. **Action Freeze:** Point at a pet, waving hand, or moving vehicle in daylight. Verify the pill switches to **Action Freeze**; tap the shutter and confirm the status toast reads **"Sharpest frame saved"** after the 3-frame burst.
4. **Night Mode & Braced Stability:** Aim into a dimly lit room or night sky. Verify the pill switches to **Night Mode**. Rest the iPhone steady against a table, ledge, or tripod for ~1 second and confirm the yellow stability icon appears next to **Night Mode**.
5. **Macro:** On `1x`, bring the camera within 5–10 cm of a flower, keyboard key, or textured surface. Verify the pill switches to **Macro** and the lens smoothly transitions to `0.5x` Ultra Wide.
6. **Haze Clear:** Point outdoors at a bright sky or hazy skyline. Verify the pill switches to **Haze Clear**, highlights hold cleanly (`-0.4 EV`), and the saved HEIF has crisp, natural contrast.
7. **Horizon Level:** Tilt the iPhone gently left and right. Watch the center horizon line rotate smoothly and snap to **yellow** with a subtle haptic tap within `±1.2°` of level.

### Tuning Thresholds
All detection thresholds live in a single struct, `SceneAnalyzerThresholds`, at the top of `ProAutoCam/SceneAnalyzer.swift`:
- `nightModeLuxThreshold` (default `18.0`): Raise to `30.0` to trigger Night Mode earlier in dim rooms.
- `motionThreshold` (default `0.065`): Lower to `0.045` for more aggressive Action Freeze on subtle movement; raise to `0.09` if hand shake triggers it too easily.
- `macroLensPositionThreshold` (default `0.16`): Adjust between `0.12` and `0.22` to fine-tune the auto-Macro trigger distance on your iPhone 14 Pro.
- `hazeContrastStdDevThreshold` (default `0.145`) & `brightSkyLumaThreshold` (default `0.72`): Adjust how eagerly **Haze Clear** engages on bright or smoggy days.
- `horizonLevelToleranceDegrees` (default `1.2`): Tighten to `0.8` for stricter architectural leveling.

# Blend View — Blender Viewer for iOS

A native **SwiftUI + Metal 3** `.blend` file viewer for iPadOS & iOS supporting Apple Silicon devices down to **A15-class (4 GB RAM)** hardware.

- **Monotoned Glassmorphism UI** with **Blender Logo Orange (`#EA7600`)** accents
- **Direct On-Device `.blend` SDNA Parser** supporting Blender **2.80 – 5.0** (`zstd`, `gzip`, and uncompressed `.blend` via disk-backed `mmap` streaming)
- **RAM-Based Limitation Tiers:** Explicit **`≤ 4 GB RAM`** safety guard vs **`> 4 GB RAM`** full-fidelity mode
- **Single App-ID Target:** Designed to sideload cleanly under Apple's Free Developer Account 3-App-ID limit (Option 2: SideStore / AltStore / Sideloadly / Xcode)

---

## How to Install on Your iPad / iPhone (Option 2: Free Personal Sideloading)

Because you are developing on **Windows**, you do **not** need a Mac! GitHub Actions compiles the native iOS `.ipa` in the cloud on `macos-latest` for free, and you sign/install it onto your device using your free Apple ID.

### Step 1 — Push This Project to GitHub & Build `BlendView-unsigned.ipa`
1. Create a new repository on [github.com](https://github.com) (public or private, e.g., `BlendView`).
2. Open PowerShell in `d:\_Personal\BlendView` and push:
   ```powershell
   cd d:\_Personal\BlendView
   git init
   git add .
   git commit -m "Initial Blend View (Blender Viewer for iOS)"
   git branch -M main
   git remote add origin https://github.com/<YOUR_USERNAME>/BlendView.git
   git push -u origin main
   ```
3. On GitHub, open the **Actions** tab → click the **Build Blend View iOS IPA** workflow run.
4. Once it finishes (~3–5 minutes), scroll down to **Artifacts** and download **`BlendView-unsigned-ipa`**, then unzip it to get **`BlendView-unsigned.ipa`**.

---

### Step 2 — Install `BlendView-unsigned.ipa` on Your iPad (Choose One)

#### Method 2A — **SideStore** (Recommended: Auto-Refreshes on iPad Without PC!)
1. Install **SideStore** on your iPad once from Windows following [sidestore.io](https://sidestore.io) (uses your free Apple ID + a one-time pairing file via USB-C).
2. Transfer `BlendView-unsigned.ipa` to your iPad (iCloud Drive, USB-C drive, or email).
3. Open **SideStore** on your iPad → **My Apps** → tap **`+`** → select `BlendView-unsigned.ipa`.
4. Enable **Developer Mode** if prompted (`Settings → Privacy & Security → Developer Mode`) and trust your Apple ID certificate (`Settings → General → VPN & Device Management`).
5. **7-Day Renewal:** Tap **Refresh All** inside SideStore on your iPad once every 7 days over Wi-Fi (no PC cable needed!).

#### Method 2B — **AltStore** (Windows + iPad over Wi-Fi)
1. Install **AltServer** on Windows from [altstore.io](https://altstore.io) along with Apple's iTunes & iCloud (non-Microsoft Store versions).
2. Plug your iPad into Windows via USB-C → install AltStore onto your iPad.
3. Transfer `BlendView-unsigned.ipa` to iPad Files → open **AltStore** → **My Apps** → **`+`** → pick `BlendView-unsigned.ipa`.
4. **7-Day Renewal:** Whenever your PC and iPad are on the same Wi-Fi, AltStore refreshes the app automatically.

#### Method 2C — **Sideloadly** (Fastest 1-Click Install from Windows)
1. Download **Sideloadly** on Windows from [sideloadly.io](https://sideloadly.io).
2. Plug your iPad into Windows via USB-C, drag `BlendView-unsigned.ipa` into Sideloadly, enter your free Apple ID, and click **Start**.
3. On your iPad, trust your certificate in `Settings → General → VPN & Device Management`.

#### Method 2D — **If You Have Access to a Mac (Xcode)**
1. Install XcodeGen (`brew install xcodegen`), run `xcodegen generate`, and open `BlendView.xcodeproj`.
2. Select the **BlendView** target → **Signing & Capabilities** → pick your free Apple ID team and change Bundle Identifier (e.g., `com.yourname.blendview`).
3. Plug in your iPad and press **Run (`⌘R`)**.

---

## Opening `.blend` Files on iPad / iOS
- Launch **Blend View** to explore the built-in studio 3D scene immediately.
- Tap the **Folder** button (top-left pill) to browse `.blend` files from **Files**, **iCloud Drive**, or a **USB-C SSD**, or tap any `.blend` file directly in the **Files** app and choose **Share → Blend View**.
- You can also run `python scripts/generate_sample_blend.py` on Windows to create a lightweight `sample_test.blend` for instant testing!

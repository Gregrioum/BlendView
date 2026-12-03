# Blend View — Blender Viewer for iOS & Web

A lightweight, client-side **WebGL2 `.blend` 3D viewer** designed for iPadOS, iOS, and desktop browsers—with a **Monotoned Glassmorphism** interface, **Blender Logo Orange (`#EA7600`)** accents, and explicit **`4 GB RAM`** vs **`> 4 GB RAM`** limitation tiers.

**[Open Blend View Web](https://gregrioum.github.io/BlendView/)**

*(Zero server uploads: your `.blend` file is parsed and rendered 100% locally on your device. Works on iPad Safari—including A15 4 GB RAM iPad mini 6 up to M4 iPad Pro—with **Share → Add to Home Screen** for a full-screen standalone app, no Developer Mode or sideloading required!)*

---

## Features

- **Direct `.blend` Parsing (Blender 2.80 – 5.0):** Supports **uncompressed**, **Zstandard (`zstd`)**, and **gzip** `.blend` files, both modern Blender 4.0+ CustomData attributes and legacy 2.8–3.x `MVert`/`MPoly`/`MLoop` meshes, plus Blender 5.0 17-byte large headers.
- **Monotoned Glassmorphism + Blender Orange UI:** Full-bleed WebGL2 studio viewport, floating frosted glass pills, collapsible Scene Objects card with visibility toggles, interactive 3D Axis Orb, and a live-preview Settings popover.
- **Shading & Inspection Modes:** **Wireframe**, **Solid** (4 monochrome studio MatCaps: *Matte Clay*, *Studio Silver*, *Obsidian*, *Zebra Check*), **Material Preview (PBR)** with packed textures, Wireframe Overlay, Backface Culling, and Camera switching.
- **RAM-Based Limitation Tiers (`≤ 4 GB` vs `> 4 GB`):**
  - **4 GB RAM Tier** *(A15 iPad mini 6, iPad 10th gen)*: `1.8 GB` safe cap, `≤ 1.5M` tris streaming cap, DPR capped at `1.5×`, packed textures skipped on files `> 250 MB` or capped at `1024 px`, and 1-tap **Evict GPU Textures**.
  - **> 4 GB RAM Tier** *(A17 Pro, M1–M4 iPads, Desktop)*: up to `10M` tris, `2048–4096 px` PBR textures, full `2×` Retina DPR & MSAA.
- **Unapplied Modifier Diagnostics:** Detects unapplied modifiers (`Subsurf`, `Mirror`, `Geometry Nodes`, etc.) and clearly shows a Base Mesh Mode badge.
- **Export:** Save high-res **PNG** viewport snapshots or export static scenes directly to binary **glTF (`.glb`)** for AR / Nomad Sculpt / Procreate.

---

## Quick Start (iPad / iPhone / Desktop)

1. Open **[gregrioum.github.io/BlendView](https://gregrioum.github.io/BlendView/)** in Safari or Chrome.
   - *On iPad/iPhone:* Tap **Share → Add to Home Screen** to install it as a full-screen app icon!
2. Tap the **Folder** button (top-left) or drag-and-drop any `.blend` file onto the window.
3. **Controls:**
   - **Touch / iPad:** 1-finger drag to orbit · 2-finger pan & pinch zoom · Double-tap to frame scene · 3-finger tap for Zen Mode · Tap X/Y/Z on the bottom-left Axis Orb to snap views.
   - **Mouse:** Left-drag orbit · Right/Middle-drag (or Shift+drag) pan · Scroll zoom.

---

## Tests

Run the `.blend` parser & `.glb` export regression checks with Node.js:

```bash
python scripts/generate_sample_blend.py
node tests/parser.test.cjs
```

---

## Native iOS / iPadOS App (`BlendView/`)

The repository also includes the native **SwiftUI + Metal 3** iOS/iPadOS project (`project.yml`, `BlendView/`, and `.github/workflows/ios.yml`) for building `BlendView-unsigned.ipa` via GitHub Actions whenever native Metal sideloading or TestFlight distribution is desired.

# WQClash Design System (`DESIGN.md`)

> Canonical visual, spatial, and interaction specification for **WQClash** — a pure Apple Silicon (`arm64`) native macOS SwiftUI spatial flight & proxy client.
> Linked Stitch Canvas Project: `8080259092078807204` (`https://stitch.google.com/projects/8080259092078807204`)

---

## 1. Aesthetic Direction & Core Philosophy

- **Architecture**: **Frameless Full-Window Spatial Cockpit** inspired by `visionOS`, `Apple Maps`, and `Flighty`.
- **Zero Horizontal Chrome**: No opaque top toolbar and no static bottom card shelf. The conformal Mercator flight chart occupies **100% of the window (`0,0` to `width,height`)** edge-to-edge behind floating macOS traffic lights.
- **Refractive Liquid Glass**: On macOS 26+, surfaces use native `.glassEffect(.regular, in:)` layered with low-opacity translucent tints (`0.67–0.78`) and a `1px` top specular rim; on macOS 14–15, surfaces fall back seamlessly to `.ultraThinMaterial` / `NSVisualEffectView`. Never layer `> 0.90` opaque white over floating spatial sheets (`spatialSheet` / `workspaceSheet`), or the ocean and flight arcs lose refraction.
- **Calm, Fixed-Skeleton Telemetry**: Live network readouts must never cause horizontal layout jitter. Speed digits, sparklines, app pills, and active connection counts occupy locked geometric widths with monospaced tabular digits (`.monospacedDigit()`) and slot residency hysteresis (`>= 4.5s`).

---

## 2. Adaptive Color Tokens (`MeridianPalette` / `P`)

### 2.1 Cartography & Ocean Atmosphere (`BaseMapCache.swift`)

| Surface | Daylight (`晴日海雾 / 晨昏航图`) | Midnight (`午夜航图`) |
| :--- | :--- | :--- |
| **Ocean Linear Gradient** | `#C5D8EC → #D9E5F1 → #EAE2E4 → #F1DDD2` | `#09101D → #0D1729 → #131A2D → #1A1A2B` |
| **Eastern Horizon Glow** | Radial `#F6C4A4` (`35%`) at `(84% W, 38% H)` | Radial `#D88666` (`15%`) + `#628AC6` (`7%`) |
| **Continent Fill** | Translucent Porcelain `#FFFFFF` (`76%`) → `#F9FBFE` (`69%`) | Translucent Slate `#1D2B42` (`82%`) → `#162236` (`77%`) |
| **Coastline & Shelf** | `#4E7298` (`34%`) + dual soft marine shelf | `#82B0E4` (`36%`) + luminous sapphire shelf |

### 2.2 Signal & UI Pigments (`MeridianTokens.swift`)

| Token | Daylight Hex | Midnight Hex | Semantic Role |
| :--- | :--- | :--- | :--- |
| `inkPrimary` | `#11151C` | `#F4F6FA` | Primary titles, IATA codes, active telemetry |
| `inkSecondary` | `#141A24` (`62%`) | `#EEF2F7` (`64%`) | Subtitles, protocol metadata, secondary labels |
| `inkTertiary` | `#141A24` (`42%`) | `#EEF2F7` (`42%`) | Quiet captions, grid watermarks, empty hints |
| `sky` / `skyInk` | `#2E6A9E` / `#1D4B75` | `#6AA3D8` / `#9CC7F0` | Great-circle mid-flight arc, active route accents |
| `jade` / `jadeInk` | `#2B8464` / `#1D6349` | `#58B690` / `#8CD6B7` | Origin anchor, healthy proxy, low RTT (`<= 80 ms`), verified purity & update ready |
| `coral` / `coralInk` | `#C26B4A` / `#944B30` | `#DE8B6B` / `#F0B39A` | Destination anchor, elevated RTT, attention & favorites |
| `wisteria` | `#58628A` | `#8E98C4` | Secondary media split-tunnel arc & YAML override tags |
| `rose` | `#B65A6A` | `#D07D8B` | Restricted region, failed probe, destructive action |
| `smartPickGradient` | `#25364D → #162131` | `#3672AC → #24507D` | Primary sculptural CTA (`✦ 智能优选航线`, `立即重启切换`) |
| `dockActiveGradient` | `#2C5584 → #1B3658` | `#346FA8 → #214872` | Active left dock icon & active region filter capsule |

---

## 3. Glass Hierarchy (`MeridianGlassModifier.swift`)

| `GlassTier` | Corner Radius | Light Tint | Dark Tint | Usage |
| :--- | :--- | :--- | :--- | :--- |
| `.spatialSheet` | `18–22pt` | `white @ 0.75` | `#101622 @ 0.78` | Left `50pt` dock, Boarding-Pass inspector, bottom-right telemetry capsule, top-right capsules |
| `.workspaceSheet` | `24pt` | `white @ 0.67` | `#0F1521 @ 0.74` | Full subpage container (`节点 / 订阅 / 连接 / 规则 / 日志 / 解锁`) over `radius: 10` blurred map |
| `.deckCard` | `15–18pt` | `white @ 0.78` | `#151D2B @ 0.72` | Node tiles, subscription cards, rule tester, unlock cards |
| `.floatingPanel` | `13–17pt` | `white @ 0.80` | `#121926 @ 0.80` | Sliding lens switcher, off-screen map edge indicators, workspace footer strips |
| `.popover` | `12–20pt` | `white @ 0.90` | `#111826 @ 0.90` | `PurityDetailPopover`, `TelemetryDetailPopover`, `UpdateReadyPopover`, Spotlight `⌘K` |
| `.pillThumb` | `capsule` | `white @ 0.98` | `#263042 @ 0.92` | Active sliding thumb inside `SlidingPill` |

---

## 4. Spatial Geometry & Screen Layout

- **Default Window**: `1280 × 820pt` (minimum `940 × 648pt`), `.windowStyle(.hiddenTitleBar)`, traffic lights vertically centered at `top: 25pt`, invisible `52pt` `TitleDrag` strip respecting `AppleActionOnDoubleClick`.
- **Far-Left Vertical Icon Dock (`NavigationDock`)**:
  - Anchored at `leading: 16pt, top: 52pt`, width `50pt`.
  - 9 slots: `视界 ⌘1`, `节点 ⌘2`, `订阅 ⌘3`, `连接 ⌘4`, `规则 ⌘5`, `日志 ⌘6`, `解锁 ⌘7`, hairline divider, `⌘K` Spotlight, `⚙ 设置 ⌘,`.
- **Left Boarding-Pass Inspector (`BoardingPassInspector`)**:
  - Anchored on `.overview` at `leading: 78pt, top: 52pt, bottom: 20pt`, width `326pt` (`298pt` below `1040pt` window width).
  - Contains app brand & system-proxy switch, 3-way quiet mode pill (`规则分流 / 全局代理 / 直接连接`), sculptural IATA Boarding-Pass card (`HFE ✈ SJC`, mileage, click-to-mask exit IP, clickable purity badge, media unlock summary), scrollable split/standby candidate list with squircle 2-letter region badges, region filter + `✦ 智能优选航线`, and subscription / `Mihomo arm64` footer.
- **Open-Ocean Projection Stage (`MercatorViewport.Stage.spatial`)**:
  - Reserves `left: 422pt` (`392pt` compact) and `bottom: 104pt` so origin/destination pins, great-circle flight arcs, distance badges, and city labels always frame cleanly inside the unobstructed right-hand ocean stage.
- **Bottom-Right Jewel Telemetry Capsule (`JewelTelemetryCapsule`)**:
  - Anchored at `trailing: 20pt, bottom: 20pt`, locked dimensions `696 × 74pt` (`520 × 74pt` below `1180pt` window width).
  - Contains locked-width download/upload readout, `128 KB/s`-floored 32-point spline sparkline, stationary vertical hairline, 3 fixed-width (`102pt`) debounced app pills, and active flow counter.
- **On-Demand Popovers & Top-Right Capsules**:
  - Purity badge opens `PurityDetailPopover` (`344pt`, dual `270°` `IPPure + Net.Coffee` gauges + 3-provider geolocation consensus) anchored outside the right edge of the Boarding-Pass card.
  - Telemetry capsule opens `TelemetryDetailPopover` (`785 × 256pt`, 2-column `10m/30m/1h` throughput graph + aggregated domain flows).
  - Silent background update readiness surfaces `UpdateReadyCapsule` (`✦ 新版本 vX.Y.Z 已就绪 · 重启切换`) to the left of `TopRightSpatialCapsule` only after Ed25519 + SHA-256 + `codesign` verification succeeds.
- **Blurred Subpage Workspace**:
  - Navigating to `⌘2–⌘7` pauses 60fps map packet animation, blurs the live map (`radius: 10`, `scale: 1.024`), switches the top-right pill to a persistent route/mode/proxy status capsule, and floats `.workspaceSheet` at `leading: 78pt, trailing: 20pt, top: 52pt, bottom: 20pt`.

---

## 5. Typography, Focus & Engineering Invariants

- **Typography**: System SF Pro + SF Mono tabular figures (`Font.ui` and `Font.telemetry` both enforce `.monospacedDigit()`). Never allow numeric telemetry changes to shift adjacent text.
- **Popover Focus Hygiene**: Buttons inside macOS `NSPopover` sheets (`PurityDetailPopover`, `TelemetryDetailPopover`, `UpdateReadyPopover`, and `GhostRow` menus) must set `.focusable(false)` and `.focusEffectDisabled()` so opening a popover never paints an unsolicited macOS focus ring around the first control.
- **Independent Ping vs. Selection**: Clicking a latency capsule (`LatencyButton`) only measures RTT for that single route and never switches the active proxy or mutates recent-route history.
- **Apple Silicon & Swift 6**: Strictly `ARCHS = arm64`, `EXCLUDED_ARCHS = x86_64`, `MACOSX_DEPLOYMENT_TARGET = 14.0`, `SWIFT_VERSION = 6.0`, `SWIFT_STRICT_CONCURRENCY = complete`, and `-Werror`.

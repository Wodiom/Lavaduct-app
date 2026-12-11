---
version: 1.0
name: Lavaduct-app-design-system
surface: native macOS app (SwiftUI), system-adaptive (light + dark)
identity: >
  Lavaduct's in-product design system, taken from Viaduct for Mac's and
  recolored to Lavaduct's own icon. It follows Apple's productivity-app model
  (Pages / Keynote / Numbers): a calm, NEUTRAL chrome that adapts to the system
  light or dark appearance, with the lava arch icon's EMBER as the single brand
  accent: symbols, selection, the primary action, focus. The chrome itself is
  greyscale; color is spent only where it carries meaning. Surfaces are built
  on Apple Liquid Glass (macOS 26 `.glassEffect`; `.ultraThinMaterial` on
  macOS 13–15). No drop shadows: depth comes from a four-step surface ladder and
  the refraction of glass. Tokens and components live in Sources/UI/Theme.swift
  and Sources/UI/Parts.swift; the Tauri app's src/theme/tokens.css carries the
  same values.

principles:
  - Follow the system. Every surface and text token is an adaptive light/dark pair.
  - Neutral chrome, one accent color. Ember is the ONLY brand hue.
  - Glass is the elevation. Surface ladder + Liquid Glass, never a drop shadow.
  - Color carries meaning. Ember = brand/primary/focus. Green = success and progress ONLY. Red = failure. Yellow = warning.
  - Motion is feedback, not flourish.
  - Hairlines, not boxes. 1px neutral borders at low opacity.
  - Type is monochrome and quiet. SF Pro, hierarchy from size/weight/spacing.

# ---------------------------------------------------------------------------
# COLOR: adaptive pairs (light | dark). Names mirror Theme.Colors.
# ---------------------------------------------------------------------------
colors:
  # Brand accent: the arch icon's lava, deep in light, bright in dark.
  primary:         "#C73C1A | #EF7A3B"
  primary-pressed: "#942A10 | #CD6731"
  on-primary:      "#FFFFFF | #1F0A05"   # text on the ember pill
  # Assets.xcassets/AccentColor carries the same pair, for native selection.

  canvas:           "#F5F5F7 | #1A1A1C"
  surface:          "#FFFFFF | #222225"
  surface-elevated: "#F0F0F2 | #2A2A2E"
  surface-card:     "#EAEAEC | #323237"

  hairline:         "black 10% | white 10%"
  hairline-soft:    "black 5%  | white 5%"
  hairline-strong:  "black 18% | white 18%"

  ink:    "#1D1D1F | #F5F5F7"   # headlines
  body:   "#3A3A3C | #D4D4D8"   # paragraph / labels
  mute:   "#6E6E73 | #98989F"   # metadata
  ash:    "#9A9AA0 | #68686E"   # disabled
  stone:  "#BFBFC4 | #49494E"   # least emphasis

  accent-green:  "#1A9D5A | #30D158"   # success & progress ONLY
  accent-red:    "#E5484D | #FF6369"   # failure / destructive
  accent-yellow: "#D4A017 | #FFC53D"   # warning

  # Brand wash: the arch's glowing crown into deep lava.
  wash-start: "#F17B3C"
  wash-end:   "#C73C1A | #BA3718"

# ---------------------------------------------------------------------------
# TYPOGRAPHY: SF Pro (system)
# ---------------------------------------------------------------------------
typography:
  numbers: "monospaced in versions and keys"
  scale:
    display-xl: { size: 40, weight: bold }
    display-lg: { size: 30, weight: semibold }
    heading-xl: { size: 22, weight: semibold, tracking: "+0.2" }
    heading-md: { size: 18, weight: semibold, tracking: "+0.2", use: "wordmark, card and sheet titles" }
    heading-sm: { size: 16, weight: medium, use: "section + drop-card titles" }
    body:       { size: 14, weight: regular, use: "default" }
    body-strong:{ size: 14, weight: medium }
    caption:    { size: 12, weight: regular, tracking: "+0.3", use: "metadata, helper text" }
    button:     { size: 13, weight: medium }
    mono:       { size: 12, weight: regular, use: "versions, the key's tail" }

spacing: { xxs: 2, xs: 4, sm: 8, md: 12, lg: 16, xl: 24, xxl: 32 }
radius:  { xs: 4, sm: 6, md: 8, lg: 10, xl: 16, full: 9999 }   # continuous corners

elevation:
  model: "Liquid Glass + surface ladder. No drop shadows."
  fallback: ".ultraThinMaterial + tint overlay (0.45) + a top-edge white highlight stroke. macOS 13–15."
  glow: "Reserved for the icon motif and live status: a soft blurred ember disc, opacity 0.16–0.30, blur 12–16."

motion:
  snappy: "spring response 0.22, damping 0.75: button press"
  settle: "spring response 0.25–0.35, damping 0.75–0.85: card morphs, phase change"
  progress: "GlassProgressBar models real work (ProgressModel): catches up when a stage finishes early, creeps toward a soft ceiling while waiting, races to 100% when the run ends."
  orbit: "ConversionOrbit: the extension's tile with six parts orbiting; each stage absorbs some, finishing absorbs the rest, holds a beat, then the done card shows."
  reduce-motion: "The orbit stops moving and parts absorb at once."

# ---------------------------------------------------------------------------
# COMPONENTS
# ---------------------------------------------------------------------------
components:
  brand-lockup: "\"Lavaduct\" wordmark in heading-md ink with the caption subtitle \"Run Chrome extensions in Firefox.\""
  buttons:
    primary:     "ember-tinted interactive glass pill, 36pt, on-primary text; gray fill and muted label when disabled, never a faded ember. One per screen."
    destructive: "the primary pill in accent-red."
    tertiary:    "clear interactive glass + hairline-strong edge, 36pt. Secondary actions are real gray buttons, not text links."
    ghost:       "text only, body color, 32pt."
  fields:
    text:   "clear glass, ink text, hairline edge (red after a failed try), 32pt"
    toggle: "switch with a green on-track, white knob"
  cards:
    raycast-card: "hairline-bordered card; glass: true floats it on Liquid Glass."
    settings-section: "a glass card titled with an SF Symbol in ember + heading-sm. A page's only card has no title."
    drop-card: "the Convert window's hero: one xl-radius glass card that morphs through empty → ready → converting → done / failed. Dashed hairline when empty, a 2pt ember edge and wash while a file is dragged over."
  tiles:
    extension-tile: "60pt xl-radius glass tile with the extension's icon, or the puzzle piece in ember. Glows in the add-on sheet."
    monogram-tile: "26–28pt glass tile with the icon or the name's first letter."
    drop-glyph: "64pt glass tile with the puzzle piece in ember."
  status:
    status-badge: "capsule, white text on a solid fill: green \"Installed in Firefox\" (with a check), ON, ACTIVE, the tier name (PRO); ember PRO on the unlock line."
    state-dot: "8pt dot: green running/installed, ash not running, red not installed."
    value-row: "18pt lead (dot or SF Symbol) → value → trailing control. Versions in mono."
    tier-row: "surface-elevated, sm radius, 52pt: browser app icons → name → price → Buy (primary when highlighted, with a 1.5pt ember edge). ACTIVE replaces price and Buy when owned."
    browser-glyph: "the browser's own app icon from the installed copy, a globe when it isn't installed."

# ---------------------------------------------------------------------------
# LAYOUT
# ---------------------------------------------------------------------------
layout:
  convert-window: >
    min 540×600. Centered column, maxWidth 440, gear button top right (opens
    Settings). Brand lockup → drop card (230pt, 300pt while converting) → one
    CTA that changes with the phase → caption notes (
    free-conversions badge in mute or ember when none are left, the free
    plan's removal banner in ember that opens the paywall) → Recently
    converted (up to 5 rows, soonest removal first) while calm.
  settings-window: >
    720×580, min 680×520, its own AppKit window (.fullSizeContentView) opened
    by ⌘, or the gear. NavigationSplitView: fixed 190pt sidebar (General ·
    License · Extensions) with Back/Forward in the toolbar | one column of glass
    cards capped at 560 on the canvas. General: App updates · Command-line tool ·
    Firefox agent (once something's installed or the agent is registered) ·
    Support. License: one untitled card (summary, problem, key row with
    Remove; until Firefox is unlimited, key field, then Activate and Buy a
    License on one row).
    Extensions: Chrome Web Store (Add to Firefox button row, weekly-update
    switch, unlock line) · Firefox (install and profile popups) · Converted
    extensions.
  paywall: "sheet, 460 wide, Viaduct's: key glyph → title → key field → error with Manage Activations → Activate → Buy a License → Not Now."
  setup: >
    Viaduct 1.5's first-launch setup, Firefox path, in place of the Convert
    window: "Set up Lavaduct" → one glass card of step rows (32pt glyph tile,
    title, explanation on the open row, green check when done; Install
    Firefox · Let Lavaduct read Firefox · Add to Firefox button · Activate a
    license with its key field) → the open step's wide primary → Later, except
    on Full Disk Access. Ends on the welcome screen: the arch mark with its
    glow → "Welcome to Lavaduct" → the ways in → Start using Lavaduct. Comes
    back open on Full Disk Access whenever macOS takes the access away.
  addon-sheet: "sheet, 340 wide: glowing tile, name, line \"… in/from Firefox\", profile chip, Open Firefox (primary), Update (tertiary), then Remove · Report a Problem · Close as ghosts."
  report-sheet: >
    Viaduct's Report a Problem sheet, 420 wide, opened by Report this issue,
    the add-on sheet's Report a Problem (over it) and Settings → Support →
    Report a Bug: title → "What happened?" box (glass, 110pt) → Email field
    (red edge and line when it doesn't look like one) → "Details Lavaduct
    adds" disclosure with the preview in mono → the relay's message in red,
    plus Open on GitHub Instead (tertiary) when nothing answered → Cancel
    (ghost) and Send (primary, gray until the form can go; "Sending…" with a
    spinner). Sent: green check, "Report sent", a line about email when one
    was given, Done. No footer disclaimer, no issue link.
  alerts: "native alerts for failures and Firefox restart questions: Not Now / Restart Firefox, or OK. A lavaduct:// link that didn't come from the Add to Firefox button asks first on the main window: 'Install “<name>” in Firefox?' (Install / Cancel) or 'Remove “<name>” from Firefox?' (Remove, destructive / Cancel), with one line saying it didn't come from the button."

dont:
  - "No drop shadows: depth is glass + ladder only."
  - "Don't spend ember on decoration; it marks the primary action, focus and info."
  - "Don't use green for anything but success/progress."
  - "Don't pin content to the top; center it."

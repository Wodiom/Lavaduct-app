import type { SVGProps } from "react";

/**
 * The few glyphs the shared components need, drawn to match the SF Symbols
 * the Mac app uses. All take currentColor and size from font-size (1em).
 */

type IconProps = SVGProps<SVGSVGElement>;

function Svg({ children, ...rest }: IconProps) {
  return (
    <svg viewBox="0 0 24 24" width="1em" height="1em" aria-hidden="true" focusable="false" {...rest}>
      {children}
    </svg>
  );
}

/**
 * puzzlepiece.extension.fill: a rounded square body, a round knob on a
 * narrow neck on the right, and a round socket cut into the left. The body
 * is centred; the knob overhangs the box.
 */
export function PuzzleIcon(props: IconProps) {
  return (
    <Svg overflow="visible" {...props}>
      <path
        fill="currentColor"
        d="M4.5 2H19.5A2 2 0 0 1 21.5 4V9.92A2.81 2.81 0 1 1 21.5 12.81V20A2 2 0 0 1 19.5 22H4.5A2 2 0 0 1 2.5 20V14.32A2.94 2.94 0 1 0 2.5 10.29V4A2 2 0 0 1 4.5 2Z"
      />
    </Svg>
  );
}

/** checkmark.circle.fill. `cutout` paints the check, usually the fill under the icon. */
export function CheckCircleIcon({ cutout = "transparent", ...props }: IconProps & { cutout?: string }) {
  return (
    <Svg {...props}>
      <circle cx="12" cy="12" r="10" fill="currentColor" />
      <path d="M7.5 12.4l3 3 6-6.4" fill="none" stroke={cutout} strokeWidth="2.2" strokeLinecap="round" strokeLinejoin="round" />
    </Svg>
  );
}

/** xmark.octagon.fill */
export function OctagonXIcon({ cutout = "transparent", ...props }: IconProps & { cutout?: string }) {
  return (
    <Svg {...props}>
      <path d="M8 2h8l6 6v8l-6 6H8l-6-6V8z" fill="currentColor" strokeLinejoin="round" />
      <path d="M9 9l6 6M15 9l-6 6" fill="none" stroke={cutout} strokeWidth="2.2" strokeLinecap="round" />
    </Svg>
  );
}

/** exclamationmark.triangle.fill */
export function WarningIcon({ cutout = "transparent", ...props }: IconProps & { cutout?: string }) {
  return (
    <Svg {...props}>
      <path d="M10.3 3.4a2 2 0 0 1 3.4 0l8.4 14.6A2 2 0 0 1 20.4 21H3.6a2 2 0 0 1-1.7-3L10.3 3.4z" fill="currentColor" />
      <path d="M12 9v4.5" fill="none" stroke={cutout} strokeWidth="2.2" strokeLinecap="round" />
      <circle cx="12" cy="17.2" r="1.3" fill={cutout} />
    </Svg>
  );
}

/** stop.fill */
export function StopIcon(props: IconProps) {
  return (
    <Svg {...props}>
      <rect x="5" y="5" width="14" height="14" rx="2.5" fill="currentColor" />
    </Svg>
  );
}

/** chevron.right */
export function ChevronRightIcon(props: IconProps) {
  return (
    <Svg {...props}>
      <path d="M9 5l7 7-7 7" fill="none" stroke="currentColor" strokeWidth="2.6" strokeLinecap="round" strokeLinejoin="round" />
    </Svg>
  );
}

/** shippingbox, the version row's glyph. */
export function BoxIcon(props: IconProps) {
  return (
    <Svg {...props}>
      <g fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinejoin="round">
        <path d="M12 2.8l8.5 4.6v9.2L12 21.2l-8.5-4.6V7.4z" />
        <path d="M3.5 7.4L12 12l8.5-4.6M12 12v9.2M7.8 5.1l8.5 4.6" />
      </g>
    </Svg>
  );
}

/** Outline glyphs share one stroke so they sit together like SF Symbols. */
function Stroke({ children, weight = 1.8, ...rest }: IconProps & { weight?: number }) {
  return (
    <Svg {...rest}>
      <g fill="none" stroke="currentColor" strokeWidth={weight} strokeLinecap="round" strokeLinejoin="round">
        {children}
      </g>
    </Svg>
  );
}

/** chevron.left */
export function ChevronLeftIcon(props: IconProps) {
  return (
    <Stroke weight={2.4} {...props}>
      <path d="M15 5l-7 7 7 7" />
    </Stroke>
  );
}

/** chevron.up.chevron.down, the popup button's mark. */
export function ChevronUpDownIcon(props: IconProps) {
  return (
    <Stroke weight={2.2} {...props}>
      <path d="M8 9.5l4-4 4 4M8 14.5l4 4 4-4" />
    </Stroke>
  );
}

/** gearshape */
export function GearIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <circle cx="12" cy="12" r="3.2" />
      <path d="M12 2.8l1.6 2.3 2.7-.7.7 2.7 2.7.7-.7 2.7L21.2 12l-2.2 1.6.7 2.7-2.7.7-.7 2.7-2.7-.7L12 21.2l-1.6-2.2-2.7.7-.7-2.7-2.7-.7.7-2.7L2.8 12l2.2-1.6-.7-2.7 2.7-.7.7-2.7 2.7.7z" />
    </Stroke>
  );
}

/** checkmark.seal */
export function SealCheckIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <path d="M12 2.6l2.3 1.7 2.8-.2.9 2.7 2.4 1.5-.9 2.7.9 2.7-2.4 1.5-.9 2.7-2.8-.2L12 21.4l-2.3-1.7-2.8.2-.9-2.7-2.4-1.5.9-2.7-.9-2.7 2.4-1.5.9-2.7 2.8.2z" />
      <path d="M8.3 12.2l2.5 2.5 4.9-5.2" />
    </Stroke>
  );
}

/** puzzlepiece.extension, outlined for the sidebar. */
export function PuzzleOutlineIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <path d="M4 8.5h4.2a2.6 2.6 0 1 1 5.2 0H17v4.2a2.6 2.6 0 1 1 0 5.2V21H4z" />
    </Stroke>
  );
}

/** flame */
export function FlameIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <path d="M12 21.2c-3.9 0-6.6-2.6-6.6-6.2 0-4.2 3.6-6.2 4.4-11 3.1 1.8 4.4 4.4 4.4 6.6 1-.6 1.6-1.6 1.8-2.8 1.6 1.6 2.6 4 2.6 6.4 0 4.2-2.8 7-6.6 7z" />
      <path d="M12 21.2c-1.6 0-2.8-1.2-2.8-2.9 0-1.9 1.6-2.8 2.2-4.6 1.8 1 3.4 2.6 3.4 4.6 0 1.7-1.2 2.9-2.8 2.9z" />
    </Stroke>
  );
}

/** terminal */
export function TerminalIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <rect x="2.8" y="4.5" width="18.4" height="15" rx="2.6" />
      <path d="M6.8 9.5l2.6 2.2-2.6 2.2M11.6 14.6h4" />
    </Stroke>
  );
}

/** ladybug */
export function LadybugIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <path d="M12 7.5c3.6 0 6.2 3 6.2 6.7 0 3.6-2.7 6.6-6.2 6.6s-6.2-3-6.2-6.6c0-3.7 2.6-6.7 6.2-6.7zM12 7.5v13.3" />
      <path d="M8.6 8.6a3.4 3.4 0 0 1 6.8 0M9.5 4.2l1 2M14.5 4.2l-1 2M5.9 12.2H3.2M18.1 12.2h2.7M6.2 16.6l-2.4 1.2M17.8 16.6l2.4 1.2" />
    </Stroke>
  );
}

/** key.fill */
export function KeyIcon(props: IconProps) {
  return (
    <Svg {...props}>
      <path
        fill="currentColor"
        fillRule="evenodd"
        d="M8 3.2a4.8 4.8 0 0 1 4.6 6.3l8.3 8.3v3.4h-3.5v-2h-2v-2h-2l-2.9-2.9A4.8 4.8 0 1 1 8 3.2zm-.6 2.6a1.5 1.5 0 1 0 0 3 1.5 1.5 0 0 0 0-3z"
      />
    </Svg>
  );
}

/** folder */
export function FolderIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <path d="M3 7.2a2 2 0 0 1 2-2h4.2l2 2.2H19a2 2 0 0 1 2 2v8.4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z" />
      <path d="M3 10h18" />
    </Stroke>
  );
}

/** arrow.clockwise */
export function ArrowClockwiseIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <path d="M19.2 12a7.2 7.2 0 1 1-2.1-5.1" />
      <path d="M17.6 3.4v3.9h-3.9" />
    </Stroke>
  );
}

/** trash */
export function TrashIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <path d="M4 6.4h16M9.4 6.4V4.2h5.2v2.2M6 6.4l1 13.2a1.6 1.6 0 0 0 1.6 1.4h6.8a1.6 1.6 0 0 0 1.6-1.4l1-13.2M10.2 10.2v7M13.8 10.2v7" />
    </Stroke>
  );
}

/** person.crop.circle */
export function PersonCircleIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <circle cx="12" cy="12" r="9.2" />
      <circle cx="12" cy="10" r="3" />
      <path d="M6.2 18.4c1.3-2 3.4-3 5.8-3s4.5 1 5.8 3" />
    </Stroke>
  );
}

/** arrow.up.forward.app */
export function OpenAppIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <rect x="3.5" y="3.5" width="17" height="17" rx="4" />
      <path d="M9.5 14.5l5-5M10.2 9.5h4.3v4.3" />
    </Stroke>
  );
}

/** clock.arrow.circlepath */
export function ClockArrowIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <path d="M4.4 13.2A7.8 7.8 0 1 0 6 6.6" />
      <path d="M3.4 4.6v4h4" />
      <path d="M12 8v4.4l3 1.8" />
    </Stroke>
  );
}

/** doc.text, an orbiting part of the converting card. */
export function DocTextIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <path d="M6 3h8l4 4v14H6z" />
      <path d="M9 11.5h6M9 15h6" />
    </Stroke>
  );
}

/** curlybraces */
export function CurlyBracesIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <path d="M8.5 4C6.5 4 6.5 5.5 6.5 7.5S6.3 11 4.5 12c1.8 1 2 2.5 2 4.5s0 3.5 2 3.5M15.5 4c2 0 2 1.5 2 3.5s.2 3.5 2 4.5c-1.8 1-2 2.5-2 4.5s0 3.5-2 3.5" />
    </Stroke>
  );
}

/** photo */
export function PhotoIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <rect x="3" y="4.5" width="18" height="15" rx="2.4" />
      <circle cx="8.6" cy="9.4" r="1.6" />
      <path d="M3.4 17l5-4.6 3.6 3.2 3.4-3 5.2 4.6" />
    </Stroke>
  );
}

/** paintbrush.pointed */
export function PaintbrushIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <path d="M20 4l-8.6 9.2M11.4 13.2c-1.6-1.4-4-.6-4.6 1.4-.5 1.6-1.4 3.4-3.2 4.2 3 1.4 7.2.6 8.4-1.6.8-1.4.6-3-.6-4z" />
    </Stroke>
  );
}

/** globe */
export function GlobeIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <circle cx="12" cy="12" r="9" />
      <path d="M3 12h18M12 3c2.4 2.6 3.6 5.6 3.6 9s-1.2 6.4-3.6 9c-2.4-2.6-3.6-5.6-3.6-9S9.6 5.6 12 3z" />
    </Stroke>
  );
}

/** compass: the Safari mark the Chrome Web Store card wears. */
export function CompassIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <circle cx="12" cy="12" r="9" />
      <path d="M15.6 8.4l-2 5.2-5.2 2 2-5.2z" />
    </Stroke>
  );
}

/** Firefox's mark at row size: the orange fox curled round the purple globe. */
export function FirefoxGlyph(props: IconProps) {
  return (
    <Svg {...props}>
      <defs>
        <linearGradient id="vd-ff-fox" x1="0" y1="0" x2="1" y2="1">
          <stop offset="0" stopColor="#ffbd4f" />
          <stop offset="0.5" stopColor="#ff6a28" />
          <stop offset="1" stopColor="#e31587" />
        </linearGradient>
        <radialGradient id="vd-ff-globe" cx="0.45" cy="0.4" r="0.6">
          <stop offset="0" stopColor="#9059ff" />
          <stop offset="1" stopColor="#3a1f9a" />
        </radialGradient>
      </defs>
      <circle cx="12" cy="12.6" r="9.2" fill="url(#vd-ff-fox)" />
      <circle cx="12.6" cy="12.2" r="5.6" fill="url(#vd-ff-globe)" />
      <path d="M4.2 9.4C5.6 5 9.6 2.8 13.2 3.2c-1.6.6-2.6 1.8-2.8 3-2.6.2-4.6 1.4-6.2 3.2z" fill="#ffd567" />
    </Svg>
  );
}

/** Safari's mark at row size: a blue compass face with its red and white needle. */
export function SafariGlyph(props: IconProps) {
  return (
    <Svg {...props}>
      <defs>
        <linearGradient id="vd-sf-face" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0" stopColor="#19d3ff" />
          <stop offset="1" stopColor="#1e64f0" />
        </linearGradient>
      </defs>
      <circle cx="12" cy="12" r="10" fill="#ffffff" />
      <circle cx="12" cy="12" r="9" fill="url(#vd-sf-face)" />
      <path d="M17.5 6.5L13.2 13.2 10.8 10.8z" fill="#ff3b30" />
      <path d="M6.5 17.5l4.3-6.7 2.4 2.4z" fill="#ffffff" />
    </Svg>
  );
}

/** doc.on.doc */
export function CopyIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <rect x="8" y="8" width="12" height="13" rx="2.2" />
      <path d="M16 8V5.2A2.2 2.2 0 0 0 13.8 3H6.2A2.2 2.2 0 0 0 4 5.2v8.6A2.2 2.2 0 0 0 6.2 16H8" />
    </Stroke>
  );
}

/** checkmark */
export function CheckIcon(props: IconProps) {
  return (
    <Stroke weight={2.2} {...props}>
      <path d="M5 12.5l4.5 4.5L19 7.5" />
    </Stroke>
  );
}

/** arrow.down.app */
export function DownloadAppIcon(props: IconProps) {
  return (
    <Stroke {...props}>
      <rect x="3.5" y="3.5" width="17" height="17" rx="4" />
      <path d="M12 7.5v8M8.6 12.4l3.4 3.4 3.4-3.4" />
    </Stroke>
  );
}

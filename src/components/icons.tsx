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

/** puzzlepiece.extension.fill: a body with knobs on the top and right. */
export function PuzzleIcon(props: IconProps) {
  return (
    <Svg {...props}>
      <g fill="currentColor">
        <rect x="2.5" y="7" width="15" height="14.5" rx="2.5" />
        <circle cx="10" cy="6" r="3.2" />
        <circle cx="18.5" cy="14.25" r="3.2" />
      </g>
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

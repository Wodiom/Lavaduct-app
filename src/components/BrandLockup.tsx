import "./BrandLockup.css";

/** The top-of-window identity anchor: the wordmark and an optional subtitle. */
export function BrandLockup({ subtitle }: { subtitle?: string }) {
  return (
    <div className="vd-brand">
      <h1 className="vd-brand__name type-heading-md">Lavaduct</h1>
      {subtitle && <p className="vd-brand__subtitle type-caption">{subtitle}</p>}
    </div>
  );
}

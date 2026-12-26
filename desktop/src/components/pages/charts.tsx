/* Single-series bars: one hue for magnitude, a tooltip per bar, and a table for screen readers. */

export interface Bar {
  label: string;
  value: number;
  /** Shown in the tooltip and table: "Tue, Dec 22: 48 min". */
  detail: string;
}

/** A round number at or above the largest value, so the gridline label reads well. */
export function niceMax(value: number): number {
  if (value <= 0) return 1;
  const step = 10 ** Math.floor(Math.log10(value));
  for (const factor of [1, 2, 2.5, 5, 10]) if (factor * step >= value) return factor * step;
  return 10 * step;
}

export function ColumnChart({
  title,
  unit,
  bars,
  ticks,
}: {
  title: string;
  unit: string;
  bars: Bar[];
  /** Which bars get a label under the axis. */
  ticks: (index: number) => boolean;
}) {
  const max = niceMax(Math.max(0, ...bars.map((b) => b.value)));
  return (
    <figure className="chart">
      <div className="chart-plot" role="img" aria-label={`${title}. ${bars.length} bars, highest ${max} ${unit}.`}>
        <div className="chart-grid" aria-hidden="true">
          <span>
            {max} {unit}
          </span>
          <span>{max / 2}</span>
          <span>0</span>
        </div>
        <div className="chart-bars">
          {bars.map((bar, i) => (
            <div key={i} className="chart-column" data-tip={bar.detail}>
              <div className="chart-bar" style={{ height: `${(bar.value / max) * 100}%` }} />
            </div>
          ))}
        </div>
      </div>
      <div className="chart-ticks" aria-hidden="true">
        {bars.map((bar, i) => (
          <span key={i}>{ticks(i) ? <b>{bar.label}</b> : null}</span>
        ))}
      </div>
      <table className="sr-only">
        <caption>{title}</caption>
        <tbody>
          {bars.map((bar, i) => (
            <tr key={i}>
              <td>{bar.detail}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </figure>
  );
}

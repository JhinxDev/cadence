import { ChartColumn } from "lucide-react";
import { useApp, usePageState, usePlaybackActions } from "../../state/CadenceContext";
import type { ListeningStats, StatsEntry, StatsRange } from "../../types/cadence";
import { formatTotal, plural } from "../../lib/format";
import { SongTable } from "../table/SongTable";
import { Segmented, Tabs } from "../ui/controls";
import { Cover } from "../ui/Cover";
import { EmptyState, Notice } from "../ui/feedback";
import { ColumnChart, type Bar } from "./charts";
import { PageHeader, Section } from "./parts";
import { useLoad } from "./useLoad";

const RANGES: Array<{ value: StatsRange; label: string }> = [
  { value: "week", label: "Week" },
  { value: "month", label: "Month" },
  { value: "year", label: "Year" },
  { value: "all", label: "All time" },
];
const BEFORE: Record<StatsRange, string> = { week: "week", month: "month", year: "year", all: "period" };

const day = (date: string, options: Intl.DateTimeFormatOptions) =>
  new Date(`${date}T12:00:00`).toLocaleDateString("en-CA", options);

/** One bar per day, per week over a year, per month over all time: bars stay wide enough to read. */
export function minuteBars(days: ListeningStats["days"], range: StatsRange): Bar[] {
  if (range === "week" || range === "month") {
    return days.map((d) => ({
      label: day(d.date, range === "week" ? { weekday: "short" } : { month: "short", day: "numeric" }),
      value: d.minutes,
      detail: `${day(d.date, { weekday: "short", month: "short", day: "numeric" })}: ${d.minutes} min`,
    }));
  }
  const groups = new Map<string, { label: string; value: number; name: string }>();
  days.forEach((d, i) => {
    const key = range === "year" ? String(Math.floor(i / 7)) : d.date.slice(0, 7);
    const group = groups.get(key) ?? {
      label: day(d.date, { month: "short" }),
      value: 0,
      name:
        range === "year"
          ? `Week of ${day(d.date, { month: "short", day: "numeric" })}`
          : day(d.date, { month: "long", year: "numeric" }),
    };
    group.value += d.minutes;
    groups.set(key, group);
  });
  return [...groups.values()].map((g) => ({ label: g.label, value: g.value, detail: `${g.name}: ${formatTotal(g.value * 60)}` }));
}

function Figure({ value, label }: { value: string; label: string }) {
  return (
    <div className="figure">
      <dt>{label}</dt>
      <dd>{value}</dd>
    </div>
  );
}

function Ranking({ entries, kind }: { entries: StatsEntry[]; kind: "artists" | "genres" | "albums" }) {
  const app = useApp();
  const max = Math.max(1, ...entries.map((e) => e.plays));
  return (
    <ol className="ranking">
      {entries.slice(0, 8).map((entry) => {
        const inner = (
          <>
            {kind === "artists" ? <Cover src={entry.artwork_url} size={32} kind="artist" shape="round" /> : null}
            <span className="ranking-name ellipsis">{entry.name}</span>
            <span className="ranking-value">{plural(entry.plays, "play")}</span>
            <span className="ranking-bar" aria-hidden="true">
              <span style={{ width: `${(entry.plays / max) * 100}%` }} />
            </span>
          </>
        );
        return (
          <li key={entry.name}>
            {kind === "artists" ? (
              <button type="button" className="ranking-row" onClick={() => app.router.navigate({ view: "artist", name: entry.name })}>
                {inner}
              </button>
            ) : (
              <div className="ranking-row">{inner}</div>
            )}
          </li>
        );
      })}
    </ol>
  );
}

function Report({ stats }: { stats: ListeningStats }) {
  const { playTracks } = usePlaybackActions();
  const [top, setTop] = usePageState<"artists" | "genres">("top", "artists");
  const change =
    stats.previous_minutes && stats.previous_minutes > 0
      ? Math.round(((stats.minutes - stats.previous_minutes) / stats.previous_minutes) * 100)
      : null;
  const songs = stats.top_tracks.flatMap((e) => (e.track ? [{ ...e.track, play_count: e.plays }] : []));

  if (!stats.plays) {
    return (
      <EmptyState icon={<ChartColumn size={32} />} title="Nothing played in this period">
        Play some music, then look again.
      </EmptyState>
    );
  }
  const hours = stats.hours.map((value, hour) => {
    const name = hour === 0 ? "12 am" : hour < 12 ? `${hour} am` : hour === 12 ? "12 pm" : `${hour - 12} pm`;
    return { label: name, value, detail: `${name}: ${plural(value, "play")}` };
  });
  const bars = minuteBars(stats.days, stats.range);

  return (
    <>
      <p className="stats-lead">
        <strong>{formatTotal(stats.minutes * 60)}</strong> of listening
        {change === null ? null : (
          <span className="muted">
            {change === 0
              ? `, the same as the ${BEFORE[stats.range]} before`
              : `, ${Math.abs(change)}% ${change > 0 ? "more" : "less"} than the ${BEFORE[stats.range]} before`}
          </span>
        )}
      </p>
      <dl className="figures">
        <Figure label="Plays" value={stats.plays.toLocaleString("en-CA")} />
        <Figure label="Different songs" value={stats.distinct_tracks.toLocaleString("en-CA")} />
        <Figure label="Artists" value={stats.distinct_artists.toLocaleString("en-CA")} />
        <Figure label="New artists" value={stats.new_artists.toLocaleString("en-CA")} />
        <Figure label="Days in a row" value={String(stats.streak_days)} />
        {stats.finished_share === null ? null : (
          <Figure label="Heard to the end" value={`${Math.round(stats.finished_share * 100)}%`} />
        )}
      </dl>
      <div className="columns">
        <Section title={stats.range === "year" ? "Minutes per week" : stats.range === "all" ? "Listening per month" : "Minutes per day"}>
          <ColumnChart
            title="Listening over time"
            unit="min"
            bars={bars}
            ticks={(i) => bars.length <= 8 || i % Math.ceil(bars.length / 6) === 0}
          />
        </Section>
        <Section title="Hours of the day">
          <ColumnChart title="Plays by hour of the day" unit="plays" bars={hours} ticks={(i) => i % 6 === 0} />
        </Section>
      </div>
      <div className="columns">
        <Section title="Top songs">
          {songs.length ? (
            <SongTable
              label="Top songs"
              tracks={songs}
              lead="number"
              columns={["plays"]}
              header={false}
              onPlay={(position) => playTracks(songs, position, { contextTitle: "Top songs" })}
            />
          ) : (
            <p className="faint">No songs to show.</p>
          )}
        </Section>
        <section className="section" aria-label="Top artists and genres">
          <Tabs
            label="Top"
            options={[
              { value: "artists", label: "Top artists" },
              { value: "genres", label: "Top genres" },
            ]}
            value={top}
            onChange={setTop}
          />
          <div role="tabpanel">
            <Ranking kind={top} entries={top === "artists" ? stats.top_artists : stats.top_genres} />
          </div>
        </section>
      </div>
    </>
  );
}

export function StatsPage() {
  const app = useApp();
  const [range, setRange] = usePageState<StatsRange>("range", "month");
  const { data, error, loading, reload } = useLoad<ListeningStats>(range, () => app.companion.stats(range));
  return (
    <div className="page">
      <PageHeader title="Stats">
        <Segmented label="Period" options={RANGES} value={range} onChange={setRange} />
      </PageHeader>
      {error ? <Notice onRetry={reload}>{error}</Notice> : null}
      {data ? (
        <div className={loading ? "is-refreshing" : ""}>
          <Report stats={data} />
        </div>
      ) : loading ? (
        <p className="faint">Adding up your listening</p>
      ) : null}
    </div>
  );
}

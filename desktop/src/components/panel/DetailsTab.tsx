import { useApp, useRelated, usePlayback, useTrackFlags } from "../../state/CadenceContext";
import { formatDate, formatDuration } from "../../lib/format";
import type { Track } from "../../types/cadence";
import { canSave } from "../menus/actions";
import { SongTable } from "../table/SongTable";
import { Button } from "../ui/Button";
import { Cover } from "../ui/Cover";
import { EmptyState, Notice } from "../ui/feedback";

function Details({ track }: { track: Track }) {
  const app = useApp();
  const { inLibrary, saving } = useTrackFlags(track);
  const related = useRelated(track);
  const rows: Array<[string, string | number | null | undefined]> = [
    ["Album", track.album],
    ["Length", formatDuration(track.duration_sec)],
    ["Year", track.year],
    ["Genre", track.genre],
    ["Plays", track.play_count],
    ["Added", formatDate(track.added_at)],
    ["Where", inLibrary ? "In your library" : "Not in your library"],
    ["Why", track.reason],
  ];
  return (
    <div className="details">
      <div className="details-cover">
        <Cover src={track.artwork_url} shape="large" />
      </div>
      <h2>{track.title}</h2>
      <p className="muted">{track.artist}</p>
      {!inLibrary && canSave(app) ? (
        <Button variant="primary" small disabled={saving} onClick={() => void app.actions.saveToLibrary(track)}>
          {saving ? "Saving" : "Save to library"}
        </Button>
      ) : null}
      <dl className="details-list selectable">
        {rows.map(([name, value]) =>
          value === null || value === undefined || value === "" ? null : (
            <div key={name}>
              <dt>{name}</dt>
              <dd>{value}</dd>
            </div>
          )
        )}
      </dl>
      {related.status === "error" ? <Notice onRetry={related.retry}>{related.error}</Notice> : null}
      {related.tracks.length ? (
        <>
          <h3 className="details-related">Similar songs</h3>
          <SongTable
            label="Similar songs"
            tracks={related.tracks}
            columns={[]}
            header={false}
            context={{ title: `Similar to ${track.title}` }}
          />
        </>
      ) : null}
    </div>
  );
}

export function DetailsTab() {
  const { currentTrack } = usePlayback();
  return currentTrack ? (
    <Details key={currentTrack.id} track={currentTrack} />
  ) : (
    <EmptyState title="Nothing playing">Details of the current song show here.</EmptyState>
  );
}

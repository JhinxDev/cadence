import { useRef, useState } from "react";
import { Ellipsis, Play, RefreshCw, Shuffle } from "lucide-react";
import { useApp, useMixes, usePageState } from "../../state/CadenceContext";
import type { MixCard, MixDetail, RadioMode } from "../../types/cadence";
import { formatTotal, plural } from "../../lib/format";
import { useHasDiscover } from "../shell/Sidebar";
import { collectionMenu } from "../menus/actions";
import { RADIO_MODES } from "../panel/QueueTab";
import { SongTable } from "../table/SongTable";
import { Button, IconButton } from "../ui/Button";
import { Segmented } from "../ui/controls";
import { EmptyState, Notice } from "../ui/feedback";
import { openMenu } from "../ui/menuStore";
import { CollectionHeader } from "./parts";
import { useLoad } from "./useLoad";

export function MixPage({ mix }: { mix: MixCard }) {
  const app = useApp();
  const { loadMixDetail, getCachedMixDetail } = useMixes();
  // A playlist of new music is always made in the Discover mode, so there is nothing to choose.
  const smart = useHasDiscover() && mix.kind !== "discovery";
  const [mode, setMode] = usePageState<RadioMode | "">("mode", "");
  const [version, setVersion] = useState(0);
  const wantsNew = useRef(false);
  const options = { mode: mode || undefined };
  const { data, error, loading, reload } = useLoad<MixDetail>(
    `${mix.id}|${mode}|${version}`,
    () => {
      const forceRefresh = wantsNew.current;
      wantsNew.current = false;
      return loadMixDetail(mix.id, undefined, { ...options, forceRefresh });
    },
    () => getCachedMixDetail(mix.id, undefined, options)
  );
  const songs = data?.tracks ?? [];
  const title = data?.mix.title && data.mix.title !== mix.id ? data.mix.title : mix.title;
  const play = (shuffle: boolean) => {
    if (songs.length) app.playback.playTracks(songs, 0, { contextTitle: title, contextKind: "mix", shuffle });
  };
  const seconds = songs.reduce((sum, t) => sum + t.duration_sec, 0);

  return (
    <div className="page">
      <CollectionHeader
        cover={mix.artwork_urls}
        kind="playlist"
        title={title}
        description={mix.reason ?? mix.subtitle}
        meta={
          songs.length ? (
            <>
              <span>{plural(songs.length, "song")}</span>
              <span>{formatTotal(seconds)}</span>
              {mix.updated_label ? <span>{mix.updated_label}</span> : null}
            </>
          ) : null
        }
        actions={
          <>
            <Button variant="primary" onClick={() => play(false)} disabled={!songs.length}>
              <Play size={16} fill="currentColor" /> Play
            </Button>
            <Button onClick={() => play(true)} disabled={!songs.length}>
              <Shuffle size={16} /> Shuffle
            </Button>
            <Button
              onClick={() => {
                wantsNew.current = true;
                setVersion((v) => v + 1);
              }}
              disabled={loading}
            >
              <RefreshCw size={16} className={loading ? "spinner" : ""} /> New version
            </Button>
            <IconButton
              label="More for this mix"
              aria-haspopup="menu"
              onClick={(event) =>
                openMenu(event, `Actions for ${title}`, collectionMenu(app, { tracks: async () => songs, play }))
              }
            >
              <Ellipsis size={18} />
            </IconButton>
          </>
        }
      />
      {smart ? (
        <Segmented
          label="How the mix picks songs"
          options={RADIO_MODES}
          value={mode || data?.mode || "balanced"}
          onChange={setMode}
        />
      ) : null}
      {error ? <Notice onRetry={reload}>{error}</Notice> : null}
      {songs.length ? (
        <div className={loading ? "is-refreshing" : ""}>
          <SongTable
            label={title}
            tracks={songs}
            columns={["album", "duration"]}
            context={{ title, kind: "mix" }}
            saveButtons={songs.some((t) => !app.actions.isInLibrary(t))}
          />
        </div>
      ) : loading ? (
        <p className="faint">Putting the mix together</p>
      ) : error ? null : (
        <EmptyState title="This mix is empty">Try New version.</EmptyState>
      )}
    </div>
  );
}

import { useEffect } from "react";
import { Disc3, House, ListMusic, Music, X } from "lucide-react";
import { useApp, useHome, useOtherDevice, useSettings, useSession } from "../../state/CadenceContext";
import type { SpeedDialItem } from "../../types/cadence";
import { formatDuration } from "../../lib/format";
import { useHasDiscover } from "../shell/Sidebar";
import { Button, IconButton } from "../ui/Button";
import { Segmented } from "../ui/controls";
import { Cover } from "../ui/Cover";
import { EmptyState } from "../ui/feedback";
import { AlbumTile, ArtistTile, CardGrid, MixTile, PageHeader, Section, SplitSongs } from "./parts";

/** The queue of another device. It never starts by itself. */
function ContinueElsewhere() {
  const { remote, continueHere, dismiss } = useOtherDevice();
  const track = remote?.queue[remote.index];
  if (!remote || !track) return null;
  return (
    <aside className="continue" aria-label="Continue from another device">
      <Cover src={track.artwork_url} size={56} />
      <div className="continue-text">
        <h3 className="ellipsis">Continue from {remote.device_name}</h3>
        <p className="ellipsis muted">
          {track.title} by {track.artist}, at {formatDuration(remote.position_sec)}
        </p>
      </div>
      <Button variant="primary" small onClick={continueHere}>
        Continue
      </Button>
      <IconButton label="Dismiss" onClick={dismiss}>
        <X size={16} />
      </IconButton>
    </aside>
  );
}

const DIAL_ICONS = { album: Disc3, playlist: ListMusic, track: Music, mix: Music };

function Shortcut({ item }: { item: SpeedDialItem }) {
  const app = useApp();
  const open = () => {
    if (item.kind === "album") {
      app.router.navigate({
        view: "album",
        album: { id: item.target_id, title: item.title, artist: item.subtitle, song_count: 0, artwork_url: item.artwork_url },
      });
      return;
    }
    const playlist = app.library.store.get().playlists.find((p) => p.id === item.target_id);
    const mix = app.home.store.get().homeFeed?.made_for_you.find((m) => m.id === item.target_id);
    if (item.kind === "playlist" && playlist) app.router.navigate({ view: "playlist", playlist });
    else if (item.kind === "mix" && mix) app.router.navigate({ view: "mix", mix });
    else void app.playSpeedDial(item);
  };
  const Icon = DIAL_ICONS[item.kind];
  return (
    <button type="button" className="shortcut" onClick={open}>
      <Cover src={item.artwork_url} size={48} />
      <span className="shortcut-text">
        <span className="ellipsis">{item.title}</span>
        <span className="ellipsis faint">
          <Icon size={12} aria-hidden="true" /> {item.subtitle}
        </span>
      </span>
    </button>
  );
}

export function HomePage() {
  const { homeFeed, selectedMood, selectMood, isLoadingHome } = useHome();
  const { visibleMoods } = useSettings();
  const { account } = useSession();
  const app = useApp();
  const hasMoods = useHasDiscover();

  useEffect(() => {
    // A new day brings a new Home.
    app.home.ensureFreshDay();
  }, [app]);

  const moods = visibleMoods.map((mood) => ({ value: mood, label: mood }));
  const feed = homeFeed;
  const mixes = feed?.made_for_you ?? [];
  // Playlists of songs the listener does not have yet, apart from the mixes of their own music.
  const discovery = mixes.filter((m) => m.kind === "discovery");
  const own = mixes.filter((m) => m.kind !== "discovery");
  const empty =
    feed &&
    !discovery.length &&
    !feed.speed_dial.length &&
    !feed.quick_picks.length &&
    !feed.listen_again.length &&
    !feed.new_in_library.length;

  return (
    <div className="page">
      <PageHeader title="Home">
        {hasMoods && moods.length > 1 ? (
          <Segmented className="pills" label="Mood" options={moods} value={selectedMood} onChange={selectMood} />
        ) : null}
      </PageHeader>

      <ContinueElsewhere />

      {!feed ? (
        <p className="faint">{isLoadingHome || account ? "Loading your music" : "Nothing to show yet"}</p>
      ) : empty ? (
        <EmptyState icon={<House size={32} />} title="Your library is empty">
          Add music to your server, then it shows up here.
        </EmptyState>
      ) : (
        <>
          {discovery.length ? (
            <Section title="New music for you">
              <CardGrid items={discovery} render={(mix) => <MixTile key={mix.id} mix={mix} />} />
            </Section>
          ) : null}

          {feed.speed_dial.length ? (
            <Section title="Shortcuts">
              <div className="shortcuts">
                {feed.speed_dial.slice(0, 8).map((item) => (
                  <Shortcut key={item.id} item={item} />
                ))}
              </div>
            </Section>
          ) : null}

          {feed.quick_picks.length ? (
            <Section
              title="Quick picks"
              action={
                <Button small onClick={() => app.playback.playTracks(feed.quick_picks, 0, { contextTitle: "Quick picks" })}>
                  Play all
                </Button>
              }
            >
              <SplitSongs label="Quick picks" tracks={feed.quick_picks.slice(0, 12)} context={{ title: "Quick picks" }} />
            </Section>
          ) : null}

          {own.length ? (
            <Section title="Made for you">
              <CardGrid items={own} render={(mix) => <MixTile key={mix.id} mix={mix} />} />
            </Section>
          ) : null}

          {feed.worth_saving?.length ? (
            <Section title="Worth saving">
              <SplitSongs
                label="Worth saving"
                tracks={feed.worth_saving.slice(0, 8)}
                context={{ title: "Worth saving" }}
                saveButtons
              />
            </Section>
          ) : null}

          {feed.listen_again.length ? (
            <Section title="Listen again">
              <CardGrid oneRow items={feed.listen_again} render={(a) => <AlbumTile key={a.id} album={a} />} />
            </Section>
          ) : null}

          {feed.new_in_library.length ? (
            <Section title="Recently added">
              <CardGrid oneRow items={feed.new_in_library} render={(a) => <AlbumTile key={a.id} album={a} />} />
            </Section>
          ) : null}

          {!hasMoods && feed.recommended_artists.length ? (
            <Section title="Artists">
              <CardGrid oneRow items={feed.recommended_artists} render={(a) => <ArtistTile key={a.id} artist={a} />} />
            </Section>
          ) : null}
        </>
      )}
    </div>
  );
}

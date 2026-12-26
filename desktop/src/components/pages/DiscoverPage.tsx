import { Play, Radio } from "lucide-react";
import { useApp, useCompanion, useHome, ALL_OPTIONAL_MOODS } from "../../state/CadenceContext";
import type { MixCard, Release } from "../../types/cadence";
import { Button } from "../ui/Button";
import { Cover } from "../ui/Cover";
import { Notice } from "../ui/feedback";
import { ArtistTile, CardGrid, PageHeader, ReleaseTile, Section } from "./parts";
import { useLoad } from "./useLoad";

function DiscoverMix({ mix }: { mix: MixCard }) {
  const app = useApp();
  return (
    <div className="feature">
      <div className="feature-cover">
        <Cover src={mix.artwork_urls} kind="playlist" shape="card" />
      </div>
      <div className="feature-text">
        <h2>{mix.title}</h2>
        <p className="muted">{mix.reason ?? mix.subtitle}</p>
        <div className="feature-actions">
          <Button variant="primary" onClick={() => void app.playMix(mix)}>
            <Play size={16} fill="currentColor" /> Play
          </Button>
          <Button onClick={() => app.router.navigate({ view: "mix", mix })}>Show songs</Button>
        </div>
      </div>
    </div>
  );
}

function NewReleases() {
  const app = useApp();
  const fromHome = () => app.home.store.get().homeFeed?.new_releases ?? null;
  const { data, error, loading, reload } = useLoad<Release[]>("releases", () => app.companion.releases(60), fromHome);
  return (
    <Section title="New releases">
      {error ? <Notice onRetry={reload}>{error}</Notice> : null}
      {data?.length ? (
        <CardGrid items={data.slice(0, 24)} render={(r) => <ReleaseTile key={r.id} release={r} byArtist />} />
      ) : (
        <p className="faint">{loading ? "Looking for new releases" : "Nothing new from your artists right now."}</p>
      )}
    </Section>
  );
}

export function DiscoverPage() {
  const app = useApp();
  const { homeFeed } = useHome();
  const { has } = useCompanion();
  const mix = homeFeed?.made_for_you.find((m) => m.id.includes("discover"));
  const artists = homeFeed?.recommended_artists ?? [];
  return (
    <div className="page">
      <PageHeader title="Discover" />
      {mix ? <DiscoverMix mix={mix} /> : null}
      {has("releases") ? <NewReleases /> : null}
      {artists.length ? (
        <Section title="Artists you might like">
          <CardGrid oneRow items={artists} render={(a) => <ArtistTile key={a.id} artist={a} subtitle={a.reason} />} />
        </Section>
      ) : null}
      <Section title="Radio by mood">
        <div className="pills">
          {ALL_OPTIONAL_MOODS.filter((m) => m !== "Discover").map((mood) => (
            <button key={mood} type="button" className="pill" onClick={() => void app.playMoodMix(mood)}>
              <Radio size={14} aria-hidden="true" /> {mood}
            </button>
          ))}
        </div>
      </Section>
    </div>
  );
}

import React, { useEffect, useState } from "react";
import { X } from "lucide-react";
import pkg from "../../../package.json";
import {
  ALL_OPTIONAL_MOODS,
  useApp,
  useCompanion,
  useDownloads,
  useOutputDevices,
  useSession,
  useSettings,
  useUpdateNotice,
} from "../../state/CadenceContext";
import { SHORTCUTS } from "../../state/keyboard";
import type { FeedbackItem } from "../../types/cadence";
import { formatBytes, plural } from "../../lib/format";
import { canSave } from "../menus/actions";
import { RADIO_MODES } from "../panel/QueueTab";
import { Button, IconButton } from "../ui/Button";
import { Segmented, Switch } from "../ui/controls";
import { Cover } from "../ui/Cover";
import { Notice } from "../ui/feedback";
import { PageHeader, Section } from "./parts";
import { useLoad } from "./useLoad";

const LIMITS = [1024, 2048, 4096, 8192, 16384, 0];

/** A setting: its name, what it does, and the control. */
function Field({ label, hint, children }: { label: string; hint?: string; children: React.ReactNode }) {
  return (
    <div className="setting">
      <div className="setting-text">
        <span className="setting-label">{label}</span>
        {hint ? <span className="faint">{hint}</span> : null}
      </div>
      <div className="setting-control">{children}</div>
    </div>
  );
}

function Toggle({
  label,
  hint,
  checked,
  onChange,
  disabled,
}: {
  label: string;
  hint?: string;
  checked: boolean;
  onChange: (value: boolean) => void;
  disabled?: boolean;
}) {
  return (
    <Field label={label} hint={hint}>
      <Switch aria-label={label} checked={checked} onChange={onChange} disabled={disabled} />
    </Field>
  );
}

function Account() {
  const { account, capabilities, signOut } = useSession();
  if (!account) return null;
  const type = account.isDemo
    ? "Demo mode, with made-up music"
    : capabilities.discovery_enabled
      ? "Cadence server"
      : "Navidrome only";
  return (
    <Section title="Account">
      <Field label={account.username} hint={account.isDemo ? type : `${account.serverUrl}, ${type}`}>
        <Button onClick={signOut}>{account.isDemo ? "Leave demo mode" : "Sign out"}</Button>
      </Field>
    </Section>
  );
}

function Playback() {
  const app = useApp();
  const { settings, updateSettings } = useSettings();
  return (
    <Section title="Playback">
      <Field label="Crossfade" hint="How long one song blends into the next">
        <select
          className="select"
          aria-label="Crossfade"
          value={settings.crossfadeDuration}
          onChange={(e) => updateSettings({ crossfadeDuration: Number(e.target.value) })}
        >
          <option value={0}>Off, gapless</option>
          {[2, 4, 6, 8].map((s) => (
            <option key={s} value={s}>
              {s} seconds
            </option>
          ))}
        </select>
      </Field>
      <Toggle
        label="Autoplay"
        hint="Keep playing similar songs when the queue ends"
        checked={settings.autoplay}
        onChange={(autoplay) => updateSettings({ autoplay })}
      />
      <Toggle
        label="Even out loudness"
        hint="Play quiet and loud songs at a similar level"
        checked={settings.loudnessLevelling}
        onChange={(loudnessLevelling) => updateSettings({ loudnessLevelling })}
      />
      <Field label="New radios start as" hint="Familiar stays with songs you know">
        <Segmented
          label="New radios start as"
          options={RADIO_MODES}
          value={settings.preferredRadioMode}
          onChange={(preferredRadioMode) => updateSettings({ preferredRadioMode })}
        />
      </Field>
      {canSave(app) ? (
        <Toggle
          label="Save songs I like"
          hint="A liked song that is not in your library is added to it"
          checked={settings.saveOnLike}
          onChange={(saveOnLike) => updateSettings({ saveOnLike })}
        />
      ) : null}
      <Toggle
        label="Keep running in the tray"
        hint="Closing the window leaves the music playing"
        checked={settings.closeToTray}
        onChange={(closeToTray) => updateSettings({ closeToTray })}
      />
    </Section>
  );
}

const JOB_STATUS = { queued: "Waiting", downloading: "Downloading", done: "Downloaded", error: "Failed", cancelled: "Cancelled" };

function Downloads() {
  const { settings, updateSettings } = useSettings();
  const {
    jobs,
    cacheStats,
    cancelDownload,
    retryDownload,
    retryFailedDownloads,
    clearFinishedDownloads,
    clearOfflineDownloads,
  } = useDownloads();
  const [confirm, setConfirm] = useState(false);
  const open = jobs.filter((j) => j.status !== "done");
  const count = cacheStats?.count ?? 0;
  return (
    <Section title="Downloads">
      <Field
        label={count ? `${plural(count, "song")} on this computer` : "Nothing downloaded yet"}
        hint={count ? formatBytes(cacheStats?.totalBytes ?? 0) : "Downloaded songs play without a connection"}
      >
        {confirm ? (
          <>
            <Button variant="ghost" onClick={() => setConfirm(false)}>
              Keep
            </Button>
            <Button
              variant="danger"
              onClick={() => {
                setConfirm(false);
                void clearOfflineDownloads();
              }}
            >
              Delete {plural(count, "download")}
            </Button>
          </>
        ) : (
          <Button disabled={!count} onClick={() => setConfirm(true)}>
            Clear downloads
          </Button>
        )}
      </Field>
      <Toggle
        label="Keep liked songs on this computer"
        hint="Liked songs from your library download by themselves, newest first"
        checked={settings.keepLikedOffline}
        onChange={(keepLikedOffline) => updateSettings({ keepLikedOffline })}
      />
      {settings.keepLikedOffline ? (
        <Field label="Space for automatic downloads" hint="Songs you download yourself are never removed">
          <select
            className="select"
            aria-label="Space for automatic downloads"
            value={settings.cacheLimitMb}
            onChange={(e) => updateSettings({ cacheLimitMb: Number(e.target.value) })}
          >
            {(LIMITS.includes(settings.cacheLimitMb) ? LIMITS : [...LIMITS, settings.cacheLimitMb]).map((mb) => (
              <option key={mb} value={mb}>
                {mb === 0 ? "No limit" : `${Number((mb / 1024).toFixed(1))} GB`}
              </option>
            ))}
          </select>
        </Field>
      ) : null}
      {open.length ? (
        <>
          <ul className="rows jobs">
            {open.slice(0, 20).map((job) => (
              <li key={job.trackId} className="row-with-action">
                <span className="row-link-text">
                  <span className="ellipsis">{job.track.title}</span>
                  <span className="faint ellipsis">
                    {job.status === "error" ? job.error : JOB_STATUS[job.status]}
                    {job.status === "downloading" && job.total
                      ? ` ${Math.round((job.received / job.total) * 100)}%`
                      : ""}
                  </span>
                </span>
                {job.status === "queued" || job.status === "downloading" ? (
                  <IconButton label={`Cancel ${job.track.title}`} onClick={() => cancelDownload(job.trackId)}>
                    <X size={14} />
                  </IconButton>
                ) : (
                  <Button small variant="ghost" onClick={() => retryDownload(job.trackId)}>
                    Retry
                  </Button>
                )}
              </li>
            ))}
          </ul>
          <div className="setting-buttons">
            {open.some((j) => j.status === "error") ? (
              <Button small onClick={() => retryFailedDownloads()}>
                Retry failed
              </Button>
            ) : null}
            <Button small variant="ghost" onClick={clearFinishedDownloads}>
              Clear the finished ones
            </Button>
          </div>
        </>
      ) : null}
    </Section>
  );
}

function Output() {
  const { supported, devices, selectedId, needsPermission, selectOutputDevice, refreshOutputDevices, requestDeviceAccess } =
    useOutputDevices();
  const { settings, updateSettings } = useSettings();
  const [name, setName] = useState(settings.deviceName);
  useEffect(() => {
    void refreshOutputDevices();
  }, [refreshOutputDevices]);
  return (
    <Section title="Output">
      <Field label="Play on" hint={supported ? undefined : "This computer's default output is used"}>
        <select
          className="select"
          aria-label="Play on"
          disabled={!supported}
          value={selectedId}
          onChange={(e) => void selectOutputDevice(e.target.value)}
        >
          <option value="">System default</option>
          {devices.map((d) => (
            <option key={d.id} value={d.id}>
              {d.label}
            </option>
          ))}
        </select>
        {needsPermission ? (
          <Button small onClick={() => void requestDeviceAccess()}>
            Show device names
          </Button>
        ) : null}
      </Field>
      <Field label="Name of this computer" hint="Shown on your other devices">
        <input
          className="input"
          aria-label="Name of this computer"
          value={name}
          maxLength={40}
          onChange={(e) => setName(e.target.value)}
          onBlur={() => {
            const value = name.trim() || settings.deviceName;
            setName(value);
            updateSettings({ deviceName: value });
          }}
          onKeyDown={(e) => e.key === "Enter" && e.currentTarget.blur()}
        />
      </Field>
    </Section>
  );
}

function Moods() {
  const { settings, updateSettings } = useSettings();
  const toggle = (mood: string) => {
    const on = settings.enabledMoods.includes(mood);
    updateSettings({
      enabledMoods: on ? settings.enabledMoods.filter((m) => m !== mood) : [...settings.enabledMoods, mood],
    });
  };
  return (
    <Section title="Moods on Home">
      <div className="pills">
        {ALL_OPTIONAL_MOODS.map((mood) => (
          <button
            key={mood}
            type="button"
            className="pill"
            aria-pressed={settings.enabledMoods.includes(mood)}
            onClick={() => toggle(mood)}
          >
            {mood}
          </button>
        ))}
      </div>
    </Section>
  );
}

function Hidden() {
  const app = useApp();
  const { data, error, reload } = useLoad<FeedbackItem[]>("feedback", () => app.companion.feedback());
  const [items, setItems] = useState<FeedbackItem[] | null>(null);
  const shown = items ?? data ?? [];
  const unhide = async (item: FeedbackItem) => {
    try {
      setItems(await app.companion.unblock(item));
    } catch {
      app.ui.showToast(`Could not bring back ${item.label}`);
    }
  };
  return (
    <Section title="Hidden songs and artists">
      {error ? <Notice onRetry={reload}>{error}</Notice> : null}
      {shown.length ? (
        <ul className="rows">
          {shown.map((item) => (
            <li key={`${item.kind}:${item.key}`} className="row-with-action">
              <div className="row-link">
                <Cover src={item.artwork_url} size={32} kind={item.kind === "artist" ? "artist" : "song"} />
                <span className="row-link-text">
                  <span className="ellipsis">{item.label}</span>
                  <span className="faint ellipsis">{item.kind === "artist" ? "Artist" : item.subtitle}</span>
                </span>
              </div>
              <Button small variant="ghost" onClick={() => void unhide(item)}>
                Undo
              </Button>
            </li>
          ))}
        </ul>
      ) : (
        <p className="faint">Nothing is hidden. "Don't play again" in a menu adds to this list.</p>
      )}
    </Section>
  );
}

function Shortcuts() {
  return (
    <Section title="Shortcuts">
      <dl className="shortcut-list">
        {SHORTCUTS.map((s) => (
          <div key={s.keys}>
            <dt>
              <kbd>{s.keys}</kbd>
            </dt>
            <dd>{s.action}</dd>
          </div>
        ))}
      </dl>
    </Section>
  );
}

function Updates() {
  const { settings, updateSettings } = useSettings();
  const { notice, open } = useUpdateNotice();
  return (
    <Section title="Updates">
      {notice ? (
        <Field label={`Version ${notice.version} is out`}>
          <Button variant="primary" onClick={() => void open(notice.url)}>
            Open the download page
          </Button>
        </Field>
      ) : null}
      <Toggle
        label="Check for new versions"
        hint="Asks GitHub once a day"
        checked={settings.checkForUpdates}
        onChange={(checkForUpdates) => updateSettings({ checkForUpdates })}
      />
    </Section>
  );
}

function About() {
  const { account, capabilities } = useSession();
  return (
    <Section title="About">
      <Field label="Cadence for Windows" hint={`Version ${pkg.version}`}>
        {null}
      </Field>
      {account && !account.isDemo && capabilities.discovery_enabled ? (
        <Field label="Server" hint={`Version ${capabilities.version}`}>
          {null}
        </Field>
      ) : null}
    </Section>
  );
}

export function SettingsPage() {
  const { has } = useCompanion();
  return (
    <div className="page">
      <PageHeader title="Settings" />
      <div className="settings">
        <div className="settings-column">
          <Account />
          <Playback />
        </div>
        <div className="settings-column">
          <Downloads />
          <Output />
          <Moods />
          {has("feedback") ? <Hidden /> : null}
        </div>
        <div className="settings-column">
          <Shortcuts />
          <Updates />
          <About />
        </div>
      </div>
    </div>
  );
}

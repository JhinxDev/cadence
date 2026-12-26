import { LogOut, Trash2, X } from "lucide-react";
import { useEffect, useId, useRef } from "react";
import pkg from "../../package.json";
import {
  ALL_OPTIONAL_MOODS,
  useDownloads,
  useSession,
  useSettings,
  useUi,
} from "../state/CadenceContext";
import type { RadioMode } from "../types/cadence";

function formatBytes(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  if (bytes < 1024 * 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
  return `${(bytes / (1024 * 1024 * 1024)).toFixed(2)} GB`;
}

export function SettingsDialog() {
  const { account, capabilities, signOut } = useSession();
  const { settings, updateSettings } = useSettings();
  const { isSettingsOpen, setIsSettingsOpen } = useUi();
  const { cacheStats, clearOfflineDownloads } = useDownloads();

  const dialogRef = useRef<HTMLDialogElement>(null);
  const crossfadeId = useId();
  const trayId = useId();
  const autoSaveId = useId();
  const radioModeId = useId();

  const isCompanionAvailable = Boolean(capabilities.discovery_enabled || account?.isDemo);

  useEffect(() => {
    const dialog = dialogRef.current;
    if (!dialog) return;
    if (isSettingsOpen && !dialog.open) {
      dialog.showModal();
    } else if (!isSettingsOpen && dialog.open) {
      dialog.close();
    }
  }, [isSettingsOpen]);

  useEffect(() => {
    const dialog = dialogRef.current;
    if (!dialog || "closedBy" in HTMLDialogElement.prototype) return;
    let pressedOutside = false;
    const isOutside = (e: PointerEvent) => {
      const r = dialog.getBoundingClientRect();
      return e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom;
    };
    const onDown = (e: PointerEvent) => {
      pressedOutside = isOutside(e);
    };
    const onUp = (e: PointerEvent) => {
      if (pressedOutside && isOutside(e)) dialog.close();
    };
    dialog.addEventListener("pointerdown", onDown);
    dialog.addEventListener("pointerup", onUp);
    return () => {
      dialog.removeEventListener("pointerdown", onDown);
      dialog.removeEventListener("pointerup", onUp);
    };
  }, []);

  const toggleMood = (mood: string) => {
    const exists = settings.enabledMoods.includes(mood);
    const next = exists
      ? settings.enabledMoods.filter((m) => m !== mood)
      : [...settings.enabledMoods, mood];
    updateSettings({ enabledMoods: next });
  };

  const engineLabel = account?.isDemo
    ? "Demo Catalog (Full Preview)"
    : capabilities.discovery_enabled
      ? capabilities.full_discovery_streaming
        ? "Cadence Companion (Full Discovery + Navidrome Save)"
        : "Cadence Companion (Discovery Previews + Library)"
      : "Direct Navidrome (OpenSubsonic)";

  return (
    <dialog
      ref={dialogRef}
      className="cadence-dialog"
      aria-labelledby="settings-title"
      {...({ closedby: "any" } as Record<string, string>)}
      onClose={() => {
        if (dialogRef.current) dialogRef.current.returnValue = "";
        setIsSettingsOpen(false);
      }}
    >
      <div className="dialog-head">
        <h1 id="settings-title">Settings</h1>
        <button
          type="button"
          className="icon-btn"
          aria-label="Close settings"
          onClick={() => dialogRef.current?.close()}
        >
          <X size={17} />
        </button>
      </div>

      <div className="dialog-body cadence-scroll">
        <section className="settings-group">
          <div className="kicker">SERVER CONNECTION</div>
          <div className="settings-row">
            <span>Server</span>
            <span style={{ color: "var(--ink-secondary)", textAlign: "right", wordBreak: "break-all" }}>
              {account?.serverUrl === "demo" ? "Built-in Demo Catalog" : account?.serverUrl}
            </span>
          </div>
          <div className="settings-row">
            <span>User</span>
            <span style={{ color: "var(--ink-secondary)" }}>{account?.username}</span>
          </div>
          <div className="settings-row">
            <span>Connection Mode</span>
            <span className={`mode-pill ${isCompanionAvailable ? "companion" : "direct"}`}>
              {engineLabel}
            </span>
          </div>
          <div className="settings-row">
            <span>App Version</span>
            <span style={{ color: "var(--ink-secondary)" }}>v{pkg.version}</span>
          </div>
          {capabilities.discovery_enabled && capabilities.version && (
            <div className="settings-row">
              <span>Companion Server</span>
              <span style={{ color: "var(--ink-secondary)" }}>v{capabilities.version}</span>
            </div>
          )}
          <div className="settings-row">
            <span>Account Session</span>
            <button
              type="button"
              className="btn-danger"
              style={{ padding: "6px 14px", fontSize: 13 }}
              onClick={() => {
                dialogRef.current?.close();
                signOut();
              }}
            >
              <LogOut size={14} />
              Sign Out
            </button>
          </div>
        </section>

        <section className="settings-group">
          <div className="kicker">PLAYBACK &amp; DESKTOP</div>
          <div className="settings-row">
            <label htmlFor={crossfadeId}>Mix &amp; Queue Crossfade</label>
            <select
              id={crossfadeId}
              className="settings-select"
              value={settings.crossfadeDuration}
              onChange={(e) => updateSettings({ crossfadeDuration: Number(e.target.value) })}
            >
              <option value={0}>Off (Gapless)</option>
              <option value={2}>2 seconds</option>
              <option value={4}>4 seconds</option>
              <option value={6}>6 seconds</option>
              <option value={8}>8 seconds</option>
            </select>
          </div>
          <div className="settings-row">
            <label htmlFor={trayId}>Keep running in System Tray when closed</label>
            <input
              id={trayId}
              type="checkbox"
              checked={settings.closeToTray}
              onChange={(e) => updateSettings({ closeToTray: e.target.checked })}
            />
          </div>
        </section>

        <section className={`settings-group${isCompanionAvailable ? "" : " muted-group"}`}>
          <div className="settings-group-head">
            <div className="kicker">DISCOVERY &amp; HOME VIBES</div>
            {!isCompanionAvailable && (
              <span className="badge badge-new">Companion Only</span>
            )}
          </div>
          {!isCompanionAvailable && (
            <p className="settings-info-note">
              You are in Direct Navidrome mode. Connect through the optional Cadence Companion server to unlock vibe-filtered Home feeds, external discovery radio, and auto-saving liked tracks.
            </p>
          )}
          <div className="settings-row">
            <label htmlFor={autoSaveId}>Auto-save liked discovery songs to Navidrome</label>
            <input
              id={autoSaveId}
              type="checkbox"
              disabled={!isCompanionAvailable || !capabilities.save_to_library_enabled}
              checked={settings.autoSaveOnLike}
              onChange={(e) => updateSettings({ autoSaveOnLike: e.target.checked })}
            />
          </div>
          <div className="settings-row">
            <label htmlFor={radioModeId}>Default Radio Mode</label>
            <select
              id={radioModeId}
              className="settings-select"
              disabled={!isCompanionAvailable}
              value={settings.preferredRadioMode}
              onChange={(e) =>
                updateSettings({ preferredRadioMode: e.target.value as RadioMode })
              }
            >
              <option value="familiar">Familiar (80/20)</option>
              <option value="balanced">Balanced (50/50)</option>
              <option value="discover">Discover (100% New)</option>
            </select>
          </div>
          <div style={{ display: "flex", gap: 6, flexWrap: "wrap", paddingTop: 4 }}>
            {ALL_OPTIONAL_MOODS.map((mood) => (
              <button
                key={mood}
                type="button"
                disabled={!isCompanionAvailable}
                className={`chip${settings.enabledMoods.includes(mood) ? " active" : ""}`}
                onClick={() => toggleMood(mood)}
              >
                {mood}
              </button>
            ))}
          </div>
        </section>

        <section className="settings-group">
          <div className="kicker">WINDOWS OFFLINE CACHE</div>
          <div className="settings-row">
            <span>Cached Songs</span>
            <span style={{ color: "var(--ink-secondary)" }}>
              {cacheStats.count} tracks ({formatBytes(cacheStats.totalBytes)})
            </span>
          </div>
          {cacheStats.cacheDir && (
            <div className="selectable" style={{ fontSize: 11, color: "var(--ink-muted)", wordBreak: "break-all" }}>
              {cacheStats.cacheDir}
            </div>
          )}
          <div className="settings-row">
            <span>Reset Local Cache</span>
            <button
              type="button"
              className="btn-glass"
              style={{ padding: "6px 12px", fontSize: 13 }}
              disabled={cacheStats.count === 0}
              onClick={() => void clearOfflineDownloads()}
            >
              <Trash2 size={14} />
              Clear Offline Files
            </button>
          </div>
        </section>
      </div>
    </dialog>
  );
}

import { LogOut, Trash2, X } from "lucide-react";
import { useEffect, useRef } from "react";
import { ALL_OPTIONAL_MOODS, useCadence } from "../state/CadenceContext";
import type { RadioMode } from "../types/cadence";

function formatBytes(bytes: number): string {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  if (bytes < 1024 * 1024 * 1024) return `${(bytes / (1024 * 1024)).toFixed(1)} MB`;
  return `${(bytes / (1024 * 1024 * 1024)).toFixed(2)} GB`;
}

export function SettingsDialog() {
  const {
    account,
    capabilities,
    settings,
    updateSettings,
    isSettingsOpen,
    setIsSettingsOpen,
    cacheStats,
    clearOfflineDownloads,
    signOut,
  } = useCadence();

  const dialogRef = useRef<HTMLDialogElement>(null);

  useEffect(() => {
    const dialog = dialogRef.current;
    if (!dialog) return;
    if (isSettingsOpen && !dialog.open) {
      dialog.showModal();
    } else if (!isSettingsOpen && dialog.open) {
      dialog.close();
    }
  }, [isSettingsOpen]);

  const toggleMood = (mood: string) => {
    const exists = settings.enabledMoods.includes(mood);
    const next = exists
      ? settings.enabledMoods.filter((m) => m !== mood)
      : [...settings.enabledMoods, mood];
    updateSettings({ enabledMoods: next });
  };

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
            <span style={{ color: "var(--ink-secondary)" }}>
              {account?.serverUrl === "demo" ? "Demo Catalog" : account?.serverUrl}
            </span>
          </div>
          <div className="settings-row">
            <span>User</span>
            <span style={{ color: "var(--ink-secondary)" }}>{account?.username}</span>
          </div>
          <div className="settings-row">
            <span>Engine Mode</span>
            <span style={{ color: "var(--ink-secondary)" }}>
              {capabilities.discovery_enabled
                ? capabilities.full_discovery_streaming
                  ? "Full Discovery + Navidrome Save"
                  : "Discovery Preview + Library"
                : "Standard OpenSubsonic"}
            </span>
          </div>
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
          <label className="settings-row">
            <span>Mix &amp; Queue Crossfade</span>
            <select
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
          </label>
          <label className="settings-row">
            <span>Keep running in System Tray when closed</span>
            <input
              type="checkbox"
              checked={settings.closeToTray}
              onChange={(e) => updateSettings({ closeToTray: e.target.checked })}
            />
          </label>
        </section>

        <section className="settings-group">
          <div className="kicker">DISCOVERY &amp; HOME VIBES</div>
          <label className="settings-row">
            <span>Auto-save liked discovery songs to Navidrome</span>
            <input
              type="checkbox"
              checked={settings.autoSaveOnLike}
              onChange={(e) => updateSettings({ autoSaveOnLike: e.target.checked })}
            />
          </label>
          <label className="settings-row">
            <span>Default Radio Mode</span>
            <select
              className="settings-select"
              value={settings.preferredRadioMode}
              onChange={(e) =>
                updateSettings({ preferredRadioMode: e.target.value as RadioMode })
              }
            >
              <option value="familiar">Familiar (80/20)</option>
              <option value="balanced">Balanced (50/50)</option>
              <option value="discover">Discover (100% New)</option>
            </select>
          </label>
          <div style={{ display: "flex", gap: 6, flexWrap: "wrap", paddingTop: 4 }}>
            {ALL_OPTIONAL_MOODS.map((mood) => (
              <button
                key={mood}
                type="button"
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
            <div style={{ fontSize: 11, color: "var(--ink-muted)", wordBreak: "break-all" }}>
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

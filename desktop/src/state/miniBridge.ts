import { emit, listen } from "@tauri-apps/api/event";
import { closeMiniPlayerWindow, openMiniPlayerWindow } from "../api/miniWindow";
import { isTauriRuntime } from "../api/offlineCache";
import {
  buildMiniPlayerState,
  clampMiniVolume,
  type MiniPlayerActionPayload,
  type MiniPlayerStatePayload,
} from "../types/miniPlayer";
import type { PlaybackController } from "../playback/playbackController";
import type { SessionController } from "./session";
import type { Settings } from "./settings";
import type { TrackActions } from "./trackActions";
import type { UiController } from "./ui";
import type { Store } from "../lib/store";

export interface MiniBridgeDeps {
  session: SessionController;
  playback: PlaybackController;
  actions: TrackActions;
  settings: Store<Settings>;
  ui: UiController;
  artworkUrlFor: (raw?: string | null) => string | null;
}

/** Feeds the mini-player window and handles its buttons, the tray menu and media keys. */
export function createMiniBridge(app: MiniBridgeDeps) {
  let lastNonZeroVolume = 0.9;

  const payload = (): MiniPlayerStatePayload => {
    const account = app.session.account;
    const playback = app.playback.state.get();
    const progress = app.playback.progress.get();
    const track = playback.currentTrack;
    const shown = track
      ? { ...track, is_starred: app.actions.isStarred(track), in_library: app.actions.isInLibrary(track) }
      : null;
    return buildMiniPlayerState({
      track: shown,
      artworkUrl: shown ? app.artworkUrlFor(shown.artwork_url) : null,
      isPlaying: playback.isPlaying,
      isBuffering: playback.isBuffering,
      currentTime: progress.currentTime,
      duration: progress.duration,
      volume: app.settings.get().volume,
      canSave: app.session.capabilities.save_to_library_enabled || account?.isDemo === true,
      isSaving: shown ? app.actions.store.get().savingTrackIds.has(shown.id) : false,
      contextTitle: playback.queue.contextTitle,
      hasAccount: Boolean(account),
    });
  };

  const send = () => {
    if (isTauriRuntime()) void emit("cadence://mini-state", payload());
  };

  const handle = (action: MiniPlayerActionPayload) => {
    const track = app.playback.state.get().currentTrack;
    switch (action.action) {
      case "toggle":
        app.playback.togglePlayPause();
        return;
      case "prev":
        app.playback.previous();
        return;
      case "next":
        app.playback.next();
        return;
      case "seek":
        app.playback.seek(action.value);
        return;
      case "volume":
        app.settings.set({ volume: clampMiniVolume(action.value) });
        return;
      case "toggle_mute":
        app.settings.set((s) => ({ volume: s.volume === 0 ? lastNonZeroVolume : 0 }));
        return;
      case "like":
        if (track) void app.actions.toggleStar(track);
        return;
      case "save":
        if (track && !app.actions.isInLibrary(track)) void app.actions.saveToLibrary(track, false);
        return;
      case "expand":
        void closeMiniPlayerWindow();
        return;
    }
  };

  const open = async () => {
    if (!isTauriRuntime()) {
      app.ui.showToast("Mini-player pop-out works in the Cadence Windows app");
      return;
    }
    try {
      await emit("cadence://mini-state", payload());
      await openMiniPlayerWindow();
      await emit("cadence://mini-state", payload());
      window.setTimeout(send, 180);
    } catch (err) {
      app.ui.showToast(err instanceof Error ? err.message : "Failed opening mini-player");
    }
  };

  /** Subscribes to the stores; returns the function that undoes it. */
  const start = (): (() => void) => {
    const volume = () => {
      const current = app.settings.get().volume;
      if (current > 0.02) lastNonZeroVolume = current;
    };
    volume();
    const unsubscribers: Array<() => void> = [app.settings.subscribe(volume)];
    if (!isTauriRuntime()) return () => unsubscribers.forEach((stop) => stop());

    let bucket = -1;
    unsubscribers.push(
      app.playback.progress.subscribe(() => {
        const next = Math.floor(app.playback.progress.get().currentTime * 4);
        if (next !== bucket) {
          bucket = next;
          send();
        }
      }),
      app.playback.state.subscribe(send),
      app.actions.store.subscribe(send),
      app.settings.subscribe(send),
      app.session.store.subscribe(send)
    );

    let stopped = false;
    const listening = (pending: Promise<() => void>) => {
      void pending.then((unlisten) => {
        if (stopped) unlisten();
        else unsubscribers.push(unlisten);
      });
    };
    listening(listen("cadence://mini-request-state", send));
    listening(
      listen<MiniPlayerActionPayload>("cadence://mini-action", (event) => {
        if (event.payload) handle(event.payload);
      })
    );
    listening(
      listen<string>("cadence://media-control", (event) => {
        if (event.payload === "play_pause") app.playback.togglePlayPause();
        else if (event.payload === "next") app.playback.next();
        else if (event.payload === "previous") app.playback.previous();
      })
    );
    return () => {
      stopped = true;
      unsubscribers.forEach((stop) => stop());
    };
  };

  return { open, start, handle, payload };
}

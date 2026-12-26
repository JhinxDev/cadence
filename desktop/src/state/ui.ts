import { createStore } from "../lib/store";
import type { PlaylistSummary, Track } from "../types/cadence";

export type PanelTab = "queue" | "lyrics" | "details";

export interface ToastAction {
  label: string;
  run: () => void;
}

export interface Toast {
  id: number;
  message: string;
  action: ToastAction | null;
}

/** Questions only a dialog can ask. Deleting a library file has its own field. */
export type DialogRequest =
  | { kind: "new-playlist"; tracks: Track[] }
  | { kind: "rename-playlist"; playlist: PlaylistSummary }
  | { kind: "delete-playlist"; playlist: PlaylistSummary };

export interface UiState {
  toast: Toast | null;
  /** The panel on the right (or below, on tall windows). */
  isPanelOpen: boolean;
  panelTab: PanelTab;
  isNowPlayingOpen: boolean;
  trackPendingDeletion: Track | null;
  dialog: DialogRequest | null;
  /** Bumped to move the cursor into the search field. */
  searchTriggerTick: number;
}

const INITIAL: UiState = {
  toast: null,
  isPanelOpen: false,
  panelTab: "queue",
  isNowPlayingOpen: false,
  trackPendingDeletion: null,
  dialog: null,
  searchTriggerTick: 0,
};

export const TOAST_MS = 3200;
/** An Undo needs time to be read and reached. */
export const TOAST_ACTION_MS = 7000;

export class UiController {
  readonly store = createStore<UiState>(INITIAL);
  private toastTimer: ReturnType<typeof setTimeout> | null = null;
  private toastId = 0;

  showToast = (message: string, action: ToastAction | null = null): void => {
    this.store.set({ toast: { id: ++this.toastId, message, action } });
    this.startToastTimer(action ? TOAST_ACTION_MS : TOAST_MS);
  };

  private startToastTimer(ms: number): void {
    if (this.toastTimer) clearTimeout(this.toastTimer);
    this.toastTimer = setTimeout(() => this.store.set({ toast: null }), ms);
  }

  /** While the pointer or focus is on the toast, it stays. */
  holdToast = (hold: boolean): void => {
    const toast = this.store.get().toast;
    if (!toast) return;
    if (!hold) this.startToastTimer(TOAST_MS);
    else if (this.toastTimer) clearTimeout(this.toastTimer);
  };

  dismissToast = (): void => {
    if (this.toastTimer) clearTimeout(this.toastTimer);
    this.store.set({ toast: null });
  };

  setPanelOpen = (open: boolean): void => this.store.set({ isPanelOpen: open });
  openPanel = (panelTab: PanelTab): void => this.store.set({ isPanelOpen: true, panelTab });
  /** A second press on the same button closes the panel. */
  togglePanel = (panelTab: PanelTab): void =>
    this.store.set((s) => ({ isPanelOpen: !(s.isPanelOpen && s.panelTab === panelTab), panelTab }));
  setPanelTab = (panelTab: PanelTab): void => this.store.set({ panelTab });
  setNowPlayingOpen = (open: boolean): void => this.store.set({ isNowPlayingOpen: open });

  requestDelete = (track: Track): void => this.store.set({ trackPendingDeletion: track });
  cancelDelete = (): void => this.store.set({ trackPendingDeletion: null });
  openDialog = (dialog: DialogRequest): void => this.store.set({ dialog });
  closeDialog = (): void => this.store.set({ dialog: null });
  triggerSearchFocus = (): void =>
    this.store.set((state) => ({ searchTriggerTick: state.searchTriggerTick + 1 }));

  reset(): void {
    this.store.set({ isNowPlayingOpen: false, trackPendingDeletion: null, dialog: null });
  }

  dispose(): void {
    if (this.toastTimer) clearTimeout(this.toastTimer);
    this.toastTimer = null;
  }
}

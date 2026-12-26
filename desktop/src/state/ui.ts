import { createStore } from "../lib/store";
import type { Track } from "../types/cadence";

export interface UiState {
  activeToast: string | null;
  isDrawerOpen: boolean;
  isSettingsOpen: boolean;
  trackPendingDeletion: Track | null;
  /** Bumped to move the cursor into the search field. */
  searchTriggerTick: number;
}

const INITIAL: UiState = {
  activeToast: null,
  isDrawerOpen: false,
  isSettingsOpen: false,
  trackPendingDeletion: null,
  searchTriggerTick: 0,
};

export class UiController {
  readonly store = createStore<UiState>(INITIAL);
  private toastTimer: ReturnType<typeof setTimeout> | null = null;

  showToast = (message: string): void => {
    this.store.set({ activeToast: message });
    if (this.toastTimer) clearTimeout(this.toastTimer);
    this.toastTimer = setTimeout(() => this.store.set({ activeToast: null }), 3000);
  };

  setDrawerOpen = (open: boolean): void => this.store.set({ isDrawerOpen: open });
  setSettingsOpen = (open: boolean): void => this.store.set({ isSettingsOpen: open });
  requestDelete = (track: Track): void => this.store.set({ trackPendingDeletion: track });
  cancelDelete = (): void => this.store.set({ trackPendingDeletion: null });
  triggerSearchFocus = (): void =>
    this.store.set((state) => ({ searchTriggerTick: state.searchTriggerTick + 1 }));

  reset(): void {
    this.store.set({ isDrawerOpen: false, isSettingsOpen: false, trackPendingDeletion: null });
  }

  dispose(): void {
    if (this.toastTimer) clearTimeout(this.toastTimer);
    this.toastTimer = null;
  }
}

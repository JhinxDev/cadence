const PRESSABLE_ROLES = new Set(["button", "switch", "checkbox", "radio", "menuitem", "tab", "option", "link"]);

/**
 * Whether Space should play or pause. Text fields keep it, and a focused button (or anything else
 * Space presses) acts on its own. A slider does not use it, so it still controls playback.
 */
export function spaceTogglesPlayback(target: EventTarget | null): boolean {
  if (!(target instanceof HTMLElement)) return true;
  if (target.isContentEditable || target.getAttribute("contenteditable") === "true") return false;
  const tag = target.tagName;
  if (tag === "TEXTAREA" || tag === "SELECT" || tag === "BUTTON" || tag === "SUMMARY") return false;
  if (tag === "A" && target.hasAttribute("href")) return false;
  // Every other kind of input is either a text field or is pressed by Space itself.
  if (tag === "INPUT") return (target as HTMLInputElement).type === "range";
  const role = target.getAttribute("role");
  return !(role && PRESSABLE_ROLES.has(role));
}

const NON_TEXT_INPUTS = new Set(["range", "checkbox", "radio", "button", "submit", "reset"]);

/** Whether letters and arrows belong to the field that has focus. */
export function isTextEntry(target: EventTarget | null): boolean {
  if (!(target instanceof HTMLElement)) return false;
  if (target.isContentEditable || target.getAttribute("contenteditable") === "true") return true;
  if (target.tagName === "TEXTAREA" || target.tagName === "SELECT") return true;
  return target.tagName === "INPUT" && !NON_TEXT_INPUTS.has((target as HTMLInputElement).type);
}

/** Menus and dialogs handle their own keys while they are open. */
export function isOverlayOpen(doc: Document = document): boolean {
  return Boolean(doc.querySelector("dialog[open], [data-menu-layer]"));
}

/** What the Settings page lists. */
export const SHORTCUTS: ReadonlyArray<{ keys: string; action: string }> = [
  { keys: "Space", action: "Play or pause" },
  { keys: "Ctrl + Right", action: "Next song" },
  { keys: "Ctrl + Left", action: "Previous song" },
  { keys: "Ctrl + Up", action: "Volume up" },
  { keys: "Ctrl + Down", action: "Volume down" },
  { keys: "L", action: "Like the song that is playing" },
  { keys: "Q", action: "Open or close the queue" },
  { keys: "Ctrl + K", action: "Search" },
  { keys: "Alt + Left or Right", action: "Back or forward" },
  { keys: "Esc", action: "Close what is open" },
  { keys: "Enter", action: "Play the selected song" },
  { keys: "Shift + F10", action: "Open the menu of the selected song" },
  { keys: "Delete", action: "Remove the selected songs from the playlist or queue" },
  { keys: "Ctrl + A", action: "Select all songs in a list" },
];

export interface ShortcutTarget {
  signedIn(): boolean;
  overlayOpen(): boolean;
  isNowPlayingOpen(): boolean;
  isPanelOpen(): boolean;
  closeNowPlaying(): void;
  closePanel(): void;
  toggleQueue(): void;
  search(): void;
  back(): void;
  forward(): void;
  togglePlayPause(): void;
  next(): void;
  previous(): void;
  changeVolume(delta: number): void;
  likeCurrent(): void;
}

const VOLUME_STEP = 0.05;

/** The window-wide shortcuts. Anything that already handled the key wins. */
export function handleShortcut(event: KeyboardEvent, app: ShortcutTarget): void {
  if (event.defaultPrevented) return;
  const command = event.ctrlKey || event.metaKey;
  const overlay = app.overlayOpen();

  // History is the window's own, signed in or not.
  if (!overlay && event.altKey && (event.key === "ArrowLeft" || event.key === "ArrowRight")) {
    event.preventDefault();
    if (event.key === "ArrowLeft") app.back();
    else app.forward();
    return;
  }
  if (!app.signedIn()) return;

  if (command && !event.altKey && event.key.toLowerCase() === "k") {
    event.preventDefault();
    if (!overlay) app.search();
    return;
  }
  if (overlay) return;

  if (event.key === "Escape") {
    if (app.isNowPlayingOpen()) app.closeNowPlaying();
    else if (app.isPanelOpen()) app.closePanel();
    else return;
    event.preventDefault();
    return;
  }
  if (event.code === "Space" && !command && !event.altKey && spaceTogglesPlayback(event.target)) {
    event.preventDefault();
    if (!event.repeat) app.togglePlayPause();
    return;
  }
  if (isTextEntry(event.target)) return;

  if (command && !event.altKey && !event.shiftKey) {
    const actions: Record<string, () => void> = {
      ArrowRight: () => app.next(),
      ArrowLeft: () => app.previous(),
      ArrowUp: () => app.changeVolume(VOLUME_STEP),
      ArrowDown: () => app.changeVolume(-VOLUME_STEP),
    };
    const action = actions[event.key];
    if (action) {
      event.preventDefault();
      action();
    }
    return;
  }
  if (command || event.altKey || event.shiftKey || event.repeat) return;
  const letter = event.key.toLowerCase();
  if (letter === "l") {
    event.preventDefault();
    app.likeCurrent();
  } else if (letter === "q") {
    event.preventDefault();
    app.toggleQueue();
  }
}

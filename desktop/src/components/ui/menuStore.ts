import type React from "react";
import { createStore } from "../../lib/store";

export interface MenuItem {
  label: string;
  icon?: React.ReactNode;
  onSelect?: () => void;
  submenu?: MenuEntry[];
  danger?: boolean;
  disabled?: boolean;
  /** Marks the current choice in a list of choices. */
  checked?: boolean;
}

/** A null entry draws a separator. */
export type MenuEntry = MenuItem | null;

export interface MenuAnchor {
  top: number;
  bottom: number;
  left: number;
  right: number;
}

export interface MenuRequest {
  id: number;
  label: string;
  items: MenuEntry[];
  anchor: MenuAnchor;
  /** Opened with the keyboard: no animation, and focus goes back afterwards. */
  fromKeyboard: boolean;
  returnFocus: HTMLElement | null;
}

export const menuStore = createStore<{ request: MenuRequest | null }>({ request: null });

let nextId = 0;

export function closeMenu(restoreFocus = false): void {
  const request = menuStore.get().request;
  if (!request) return;
  menuStore.set({ request: null });
  if (restoreFocus && request.returnFocus?.isConnected) request.returnFocus.focus();
}

/** Drops empty groups, so no menu starts, ends or doubles up on a separator. */
export function tidy(items: MenuEntry[]): MenuEntry[] {
  return items.filter((item, i) => {
    if (item) return true;
    const before = items.slice(0, i).reverse().find((x) => x !== undefined);
    return Boolean(before) && items.slice(i + 1).some(Boolean);
  });
}

/** Opens the menu for a click on a button, a right-click, or the Menu key. */
export function openMenu(event: React.MouseEvent, label: string, items: MenuEntry[]): void {
  event.preventDefault();
  event.stopPropagation();
  const target = event.currentTarget as HTMLElement;
  const rect = target.getBoundingClientRect();
  // A right-click has a point; a button or the keyboard anchors to the element itself.
  const pointer = event.type === "contextmenu" && event.button === 2;
  const anchor = pointer
    ? { top: event.clientY, bottom: event.clientY, left: event.clientX, right: event.clientX }
    : event.type === "contextmenu"
      ? { top: rect.bottom, bottom: rect.bottom, left: rect.left + 48, right: rect.left + 48 }
      : rect;
  const fromKeyboard = event.type === "contextmenu" ? event.button !== 2 : event.detail === 0;
  menuStore.set({
    request: {
      id: ++nextId,
      label,
      items: tidy(items),
      anchor,
      fromKeyboard,
      returnFocus: (document.activeElement as HTMLElement | null) ?? target,
    },
  });
}

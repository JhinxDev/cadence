import React, { useEffect, useLayoutEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { Check, ChevronRight } from "lucide-react";
import { useStore } from "../../lib/store";
import { closeMenu, menuStore, type MenuAnchor, type MenuEntry, type MenuItem, type MenuRequest } from "./menuStore";

const EDGE = 8;

/** Puts the menu beside its anchor and keeps all of it inside the window. */
export function placeMenu(
  anchor: MenuAnchor,
  size: { width: number; height: number },
  viewport: { width: number; height: number },
  side: "below" | "beside" = "below"
): { left: number; top: number } {
  let left = side === "beside" ? anchor.right : anchor.left;
  if (left + size.width > viewport.width - EDGE) {
    left = (side === "beside" ? anchor.left : anchor.right) - size.width;
  }
  let top = side === "beside" ? anchor.top - 4 : anchor.bottom;
  if (top + size.height > viewport.height - EDGE) {
    top = (side === "beside" ? anchor.bottom + 4 : anchor.top) - size.height;
  }
  const clamp = (value: number, max: number) => Math.max(EDGE, Math.min(value, max));
  return {
    left: clamp(left, viewport.width - size.width - EDGE),
    top: clamp(top, viewport.height - size.height - EDGE),
  };
}

const itemsOf = (list: HTMLElement | null) =>
  Array.from(list?.querySelectorAll<HTMLButtonElement>(':scope > [role="menuitem"]') ?? []);

interface ListProps {
  label: string;
  items: MenuEntry[];
  anchor: MenuAnchor;
  side?: "below" | "beside";
  fromKeyboard: boolean;
  /** Close this level and give focus back to whatever opened it. */
  onBack: () => void;
}

function MenuList({ label, items, anchor, side = "below", fromKeyboard, onBack }: ListProps) {
  const list = useRef<HTMLDivElement>(null);
  const [open, setOpen] = useState<{ index: number; anchor: MenuAnchor; keyboard: boolean } | null>(null);

  useLayoutEffect(() => {
    const element = list.current;
    if (!element) return;
    const { offsetWidth: width, offsetHeight: height } = element;
    const at = placeMenu(anchor, { width, height }, { width: window.innerWidth, height: window.innerHeight }, side);
    element.style.left = `${at.left}px`;
    element.style.top = `${at.top}px`;
    element.style.transformOrigin = `${anchor.left > at.left ? "right" : "left"} ${at.top < anchor.top ? "bottom" : "top"}`;
    // The keyboard starts on the first item; a pointer only needs the menu to hold the focus.
    if (fromKeyboard) itemsOf(element)[0]?.focus({ preventScroll: true });
    else element.focus({ preventScroll: true });
  }, [anchor, side, fromKeyboard]);

  const openSub = (index: number, button: HTMLElement, keyboard: boolean) =>
    setOpen({ index, anchor: button.getBoundingClientRect(), keyboard });

  const select = (item: MenuItem, index: number, event: React.MouseEvent) => {
    if (item.disabled) return;
    if (item.submenu) {
      openSub(index, event.currentTarget as HTMLElement, event.detail === 0);
      return;
    }
    // Focus goes back first, so an action that opens a dialog keeps it.
    closeMenu(true);
    item.onSelect?.();
  };

  const onKeyDown = (event: React.KeyboardEvent) => {
    const buttons = itemsOf(list.current);
    const index = buttons.indexOf(document.activeElement as HTMLButtonElement);
    const focus = (i: number) => buttons[(i + buttons.length) % buttons.length]?.focus();
    if (event.key === "ArrowDown") focus(index + 1);
    else if (event.key === "ArrowUp") focus(index < 0 ? -1 : index - 1);
    else if (event.key === "Home") focus(0);
    else if (event.key === "End") focus(-1);
    else if (event.key === "Escape" || (event.key === "ArrowLeft" && side === "beside")) onBack();
    else if (event.key === "Tab") closeMenu(true);
    else if (event.key === "ArrowRight" && buttons[index]?.getAttribute("aria-haspopup")) {
      openSub(Number(buttons[index].dataset.index), buttons[index], true);
    } else return;
    event.preventDefault();
    event.stopPropagation();
  };

  const sub = open ? items[open.index] : null;

  return (
    <>
      <div
        ref={list}
        className={`menu${fromKeyboard ? "" : " is-pointer"}`}
        role="menu"
        aria-label={label}
        tabIndex={-1}
        onKeyDown={onKeyDown}
      >
        {items.map((item, index) =>
          item ? (
            <button
              key={`${item.label}-${index}`}
              type="button"
              role="menuitem"
              tabIndex={-1}
              data-index={index}
              className={item.danger ? "is-danger" : undefined}
              aria-disabled={item.disabled || undefined}
              aria-haspopup={item.submenu ? "menu" : undefined}
              aria-expanded={item.submenu ? open?.index === index : undefined}
              onClick={(event) => select(item, index, event)}
              onPointerEnter={(event) => {
                if (item.submenu) openSub(index, event.currentTarget, false);
                else setOpen(null);
              }}
            >
              {item.icon}
              <span className="menu-label ellipsis">{item.label}</span>
              {item.checked ? <Check size={16} aria-label="selected" /> : null}
              {item.submenu ? <ChevronRight size={16} aria-hidden="true" /> : null}
            </button>
          ) : (
            <div key={`separator-${index}`} role="separator" />
          )
        )}
      </div>
      {open && sub?.submenu ? (
        <MenuList
          key={open.index}
          label={sub.label}
          items={sub.submenu}
          anchor={open.anchor}
          side="beside"
          fromKeyboard={open.keyboard}
          onBack={() => {
            setOpen(null);
            itemsOf(list.current)
              .find((b) => Number(b.dataset.index) === open.index)
              ?.focus();
          }}
        />
      ) : null}
    </>
  );
}

function OpenMenu({ request }: { request: MenuRequest }) {
  const layer = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const dismiss = () => closeMenu(false);
    const onPointer = (event: PointerEvent) => {
      if (!layer.current?.contains(event.target as Node)) closeMenu(false);
    };
    const onScroll = (event: Event) => {
      if (!layer.current?.contains(event.target as Node)) closeMenu(false);
    };
    document.addEventListener("pointerdown", onPointer, true);
    window.addEventListener("resize", dismiss);
    window.addEventListener("blur", dismiss);
    window.addEventListener("wheel", onScroll, { passive: true });
    return () => {
      document.removeEventListener("pointerdown", onPointer, true);
      window.removeEventListener("resize", dismiss);
      window.removeEventListener("blur", dismiss);
      window.removeEventListener("wheel", onScroll);
    };
  }, []);

  return (
    <div ref={layer} data-menu-layer="" onContextMenu={(e) => e.preventDefault()}>
      <MenuList
        label={request.label}
        items={request.items}
        anchor={request.anchor}
        fromKeyboard={request.fromKeyboard}
        onBack={() => closeMenu(true)}
      />
    </div>
  );
}

export function MenuHost() {
  const { request } = useStore(menuStore);
  return request ? createPortal(<OpenMenu key={request.id} request={request} />, document.body) : null;
}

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

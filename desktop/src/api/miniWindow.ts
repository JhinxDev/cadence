import { invoke } from "@tauri-apps/api/core";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { isTauriRuntime } from "./offlineCache";

export async function openMiniPlayerWindow(): Promise<void> {
  if (!isTauriRuntime()) return;
  await invoke<void>("open_mini_player");
}

export async function closeMiniPlayerWindow(): Promise<void> {
  if (!isTauriRuntime()) return;
  await invoke<void>("close_mini_player");
}

export async function setMiniAlwaysOnTop(enabled: boolean): Promise<boolean> {
  if (!isTauriRuntime()) return enabled;
  return invoke<boolean>("set_mini_always_on_top", { enabled });
}

export async function getMiniAlwaysOnTop(): Promise<boolean> {
  if (!isTauriRuntime()) return true;
  return invoke<boolean>("get_mini_always_on_top");
}

export async function startMiniWindowDragging(): Promise<void> {
  if (!isTauriRuntime()) return;
  try {
    await getCurrentWindow().startDragging();
  } catch {
    // Ignore drag start failures when focus/capture is already released
  }
}

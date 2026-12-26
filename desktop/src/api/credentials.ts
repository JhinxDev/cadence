import { invoke } from "@tauri-apps/api/core";
import { isTauriRuntime } from "./offlineCache";

/*
 * The Navidrome password is kept in Windows Credential Manager. In a plain browser (development)
 * it lives in memory only and is gone after a reload.
 */
const memory = new Map<string, string>();

export async function savePassword(account: string, password: string): Promise<boolean> {
  if (!isTauriRuntime()) {
    memory.set(account, password);
    return true;
  }
  try {
    await invoke<void>("credential_set", { account, password });
    return true;
  } catch {
    return false;
  }
}

/** Null when nothing is stored, undefined when the store could not be read. */
export async function loadPassword(account: string): Promise<string | null | undefined> {
  if (!isTauriRuntime()) return memory.get(account) ?? null;
  try {
    return await invoke<string | null>("credential_get", { account });
  } catch {
    return undefined;
  }
}

export async function deletePassword(account: string): Promise<void> {
  memory.delete(account);
  if (!isTauriRuntime()) return;
  try {
    await invoke<void>("credential_delete", { account });
  } catch {
    // Nothing stored, or the store is unavailable
  }
}

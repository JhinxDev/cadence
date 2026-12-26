import { Maximize2, Mic, Moon, PictureInPicture2, Speaker } from "lucide-react";
import type { CadenceApp } from "../../state/app";
import type { MenuEntry } from "../ui/menuStore";

export function sleepMenu(app: CadenceApp): MenuEntry[] {
  const timer = app.playback.state.get().sleepTimer;
  return [
    { label: "Off", checked: !timer, onSelect: () => app.playback.setSleepTimer(null) },
    ...[15, 30, 45, 60].map((minutes) => ({
      label: `${minutes} minutes`,
      onSelect: () => {
        app.playback.setSleepTimer({ minutes });
        app.ui.showToast(`Playback stops in ${minutes} minutes`);
      },
    })),
    {
      label: "End of this song",
      checked: timer?.kind === "end_of_song",
      onSelect: () => app.playback.setSleepTimer({ endOfSong: true }),
    },
  ];
}

export function outputMenu(app: CadenceApp): MenuEntry[] {
  const { supported, devices, selectedId, needsPermission } = app.outputs.state.get();
  if (!supported) return [{ label: "This computer's default output is used", disabled: true }];
  const items: MenuEntry[] = [
    { label: "System default", checked: !selectedId, onSelect: () => void app.outputs.select("") },
    ...devices.map((device) => ({
      label: device.label,
      checked: device.id === selectedId,
      onSelect: () => void app.outputs.select(device.id),
    })),
  ];
  if (needsPermission) {
    items.push(null, { label: "Show device names", onSelect: () => void app.outputs.requestDeviceAccess() });
  }
  return items;
}

/** What has no button when the player bar is narrow. */
export function moreControlsMenu(app: CadenceApp, openMiniPlayer: () => void): MenuEntry[] {
  return [
    { label: "Lyrics", icon: <Mic size={16} />, onSelect: () => app.ui.openPanel("lyrics") },
    { label: "Play on", icon: <Speaker size={16} />, submenu: outputMenu(app) },
    { label: "Sleep timer", icon: <Moon size={16} />, submenu: sleepMenu(app) },
    { label: "Mini player", icon: <PictureInPicture2 size={16} />, onSelect: openMiniPlayer },
    { label: "Full screen", icon: <Maximize2 size={16} />, onSelect: () => app.ui.setNowPlayingOpen(true) },
  ];
}

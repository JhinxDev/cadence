import { useEffect, useRef, useState } from "react";
import { Volume1, Volume2, VolumeX } from "lucide-react";
import { useSettings, useToggleMute } from "../../state/CadenceContext";
import { IconButton } from "../ui/Button";
import { Slider } from "../ui/controls";

/** The speaker mutes. Where the slider has no room beside it, it opens above. */
export function Volume() {
  const { settings, updateSettings } = useSettings();
  const toggleMute = useToggleMute();
  const [open, setOpen] = useState(false);
  const root = useRef<HTMLDivElement>(null);
  const volume = settings.volume;
  const Icon = volume === 0 ? VolumeX : volume < 0.5 ? Volume1 : Volume2;

  useEffect(() => {
    if (!open) return;
    const close = (event: Event) => {
      if (!root.current?.contains(event.target as Node)) setOpen(false);
    };
    document.addEventListener("pointerdown", close);
    document.addEventListener("focusin", close);
    return () => {
      document.removeEventListener("pointerdown", close);
      document.removeEventListener("focusin", close);
    };
  }, [open]);

  return (
    <div
      ref={root}
      className={`volume${open ? " is-open" : ""}`}
      onPointerEnter={() => setOpen(true)}
      onPointerLeave={() => setOpen(false)}
      onFocus={() => setOpen(true)}
    >
      <IconButton label={volume === 0 ? "Unmute" : "Mute"} onClick={toggleMute}>
        <Icon size={18} />
      </IconButton>
      <div className="volume-slider">
        <Slider
          label="Volume"
          value={Math.round(volume * 100)}
          max={100}
          valueText={`${Math.round(volume * 100)} percent`}
          onChange={(value) => updateSettings({ volume: value / 100 })}
        />
      </div>
    </div>
  );
}

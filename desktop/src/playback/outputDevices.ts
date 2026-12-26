import { createStore } from "../lib/store";

export interface OutputDevice {
  id: string;
  label: string;
}

export interface OutputState {
  supported: boolean;
  devices: OutputDevice[];
  /** What the listener chose; empty is the system default. Kept when the device goes away. */
  selectedId: string;
  /** Where sound goes right now. */
  activeId: string;
  /** Windows hides device names until audio access is granted once. */
  needsPermission: boolean;
}

export class OutputDeviceController {
  readonly state = createStore<OutputState>({
    supported: false,
    devices: [],
    selectedId: "",
    activeId: "",
    needsPermission: false,
  });
  private stopListening: (() => void) | null = null;
  private sequence = 0;

  constructor(
    private readonly options: {
      setSinkId: (id: string) => Promise<void>;
      preference: () => string;
      savePreference: (id: string) => void;
      notify: (message: string) => void;
    }
  ) {}

  private media(): MediaDevices | null {
    if (typeof navigator === "undefined") return null;
    const media = navigator.mediaDevices as MediaDevices | undefined;
    return media && typeof media.enumerateDevices === "function" ? media : null;
  }

  start(): void {
    const media = this.media();
    const supported =
      Boolean(media) && typeof HTMLMediaElement !== "undefined" && "setSinkId" in HTMLMediaElement.prototype;
    this.state.set({ supported, selectedId: this.options.preference() });
    if (!media || !supported) return;
    const onChange = () => void this.refresh();
    media.addEventListener?.("devicechange", onChange);
    this.stopListening = () => media.removeEventListener?.("devicechange", onChange);
    if (this.options.preference()) void this.refresh();
  }

  stop(): void {
    this.stopListening?.();
    this.stopListening = null;
  }

  async refresh(): Promise<void> {
    const media = this.media();
    if (!media) return;
    const sequence = ++this.sequence;
    let raw: MediaDeviceInfo[];
    try {
      raw = await media.enumerateDevices();
    } catch {
      return;
    }
    if (sequence !== this.sequence) return;
    const outputs = raw.filter((device) => device.kind === "audiooutput");
    const devices = outputs
      .filter((device) => device.deviceId && device.deviceId !== "default")
      .map((device, index) => ({ id: device.deviceId, label: device.label || `Speakers ${index + 1}` }));
    this.state.set({
      devices,
      needsPermission: outputs.length > 0 && outputs.every((device) => !device.label),
    });
    const wanted = this.options.preference();
    const available = !wanted || devices.some((device) => device.id === wanted);
    const previous = this.state.get().activeId;
    await this.apply(available ? wanted : "");
    if (!available && previous === wanted) {
      this.options.notify("Audio device disconnected. Playing on the default device.");
    }
  }

  async select(id: string): Promise<void> {
    this.options.savePreference(id);
    this.state.set({ selectedId: id });
    await this.apply(id);
  }

  private async apply(id: string): Promise<void> {
    try {
      await this.options.setSinkId(id);
      this.state.set({ activeId: id });
    } catch {
      this.options.notify("That audio device could not be used. Playing on the default device.");
      try {
        await this.options.setSinkId("");
      } catch {
        // The default device is what the element already uses
      }
      this.state.set({ activeId: "" });
    }
  }

  /** Asks once for audio access so device names become visible, then releases the microphone. */
  async requestDeviceAccess(): Promise<boolean> {
    const media = this.media();
    if (!media?.getUserMedia) return false;
    try {
      const stream = await media.getUserMedia({ audio: true });
      for (const track of stream.getTracks()) track.stop();
    } catch {
      return false;
    }
    await this.refresh();
    return true;
  }
}

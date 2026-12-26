import { useRef, useState } from "react";
import { X } from "lucide-react";
import { usePlayback, useUiActions, useUiState, type PanelTab } from "../../state/CadenceContext";
import { readJson, writeJson } from "../../lib/storage";
import { IconButton } from "../ui/Button";
import { Tabs } from "../ui/controls";
import { DetailsTab } from "./DetailsTab";
import { LyricsView } from "./LyricsView";
import { QueueTab } from "./QueueTab";

const TABS: Array<{ value: PanelTab; label: string }> = [
  { value: "queue", label: "Queue" },
  { value: "lyrics", label: "Lyrics" },
  { value: "details", label: "Details" },
];
const HEIGHT_KEY = "cadence.ui.dockHeight";
const MIN_HEIGHT = 200;

const clampHeight = (height: number) =>
  Math.round(Math.max(MIN_HEIGHT, Math.min(height, window.innerHeight - 320)));

function LyricsTab() {
  const { currentTrack } = usePlayback();
  return <LyricsView track={currentTrack} />;
}

export type PanelMode = "side" | "over" | "below";

export function Panel({ mode }: { mode: PanelMode }) {
  const ui = useUiActions();
  const tab = useUiState((s) => s.panelTab);
  const [height, setHeight] = useState(() => readJson<number>(HEIGHT_KEY, 380));
  const drag = useRef<{ y: number; height: number } | null>(null);

  const resize = (next: number) => {
    const value = clampHeight(next);
    setHeight(value);
    writeJson(HEIGHT_KEY, value);
  };

  return (
    <aside
      className={`panel is-${mode}`}
      aria-label="Queue, lyrics and details"
      style={mode === "below" ? { height: clampHeight(height) } : undefined}
    >
      {mode === "below" ? (
        <div
          className="panel-resize"
          role="separator"
          aria-orientation="horizontal"
          aria-label="Height of the panel"
          aria-valuenow={height}
          aria-valuemin={MIN_HEIGHT}
          tabIndex={0}
          onPointerDown={(event) => {
            drag.current = { y: event.clientY, height: clampHeight(height) };
            event.currentTarget.setPointerCapture(event.pointerId);
          }}
          onPointerMove={(event) => {
            if (drag.current) resize(drag.current.height + drag.current.y - event.clientY);
          }}
          onPointerUp={() => (drag.current = null)}
          onKeyDown={(event) => {
            if (event.key !== "ArrowUp" && event.key !== "ArrowDown") return;
            event.preventDefault();
            resize(clampHeight(height) + (event.key === "ArrowUp" ? 40 : -40));
          }}
        />
      ) : null}
      <div className="panel-head">
        <Tabs label="Panel" options={TABS} value={tab} onChange={ui.setPanelTab} />
        <IconButton label="Close panel" onClick={() => ui.setPanelOpen(false)}>
          <X size={18} />
        </IconButton>
      </div>
      <div className="panel-body" role="tabpanel" data-scroll={tab === "lyrics" ? undefined : ""}>
        {tab === "queue" ? <QueueTab /> : tab === "lyrics" ? <LyricsTab /> : <DetailsTab />}
      </div>
    </aside>
  );
}

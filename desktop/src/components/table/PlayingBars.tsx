import { useIsPlaying } from "../../state/CadenceContext";

/** Moves while music plays and rests while it is paused. */
export function PlayingBars() {
  const playing = useIsPlaying();
  return (
    <span className={`playing-bars${playing ? " is-moving" : ""}`} role="img" aria-label={playing ? "Playing" : "Paused"}>
      <i />
      <i />
      <i />
    </span>
  );
}

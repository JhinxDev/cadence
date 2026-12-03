import { getCurrentWindow } from "@tauri-apps/api/window";
import React from "react";
import ReactDOM from "react-dom/client";
import App from "./App";
import { isTauriRuntime } from "./api/offlineCache";
import { MiniPlayerApp } from "./components/MiniPlayerApp";
import "./styles/cadence.css";

function detectMiniWindow(): boolean {
  if (typeof window === "undefined") return false;
  if (new URLSearchParams(window.location.search).get("window") === "mini") {
    return true;
  }
  if (isTauriRuntime()) {
    try {
      return getCurrentWindow().label === "mini";
    } catch {
      return false;
    }
  }
  return false;
}

const isMiniWindow = detectMiniWindow();

if (isMiniWindow) {
  document.documentElement.classList.add("mini-mode");
}

ReactDOM.createRoot(document.getElementById("root")!).render(
  <React.StrictMode>
    {isMiniWindow ? <MiniPlayerApp /> : <App />}
  </React.StrictMode>
);

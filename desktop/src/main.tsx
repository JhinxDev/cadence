/// <reference types="vite/client" />
import { getCurrentWindow } from "@tauri-apps/api/window";
import React from "react";
import ReactDOM from "react-dom/client";
import "@fontsource-variable/inter/wght.css";
import App from "./App";
import { isTauriRuntime } from "./api/offlineCache";
import { MiniPlayerApp } from "./components/mini/MiniPlayerApp";
import { createCadenceApp } from "./state/app";
import "./styles/index.css";
import "./styles/mini.css";

function detectMiniWindow(): boolean {
  if (new URLSearchParams(window.location.search).get("window") === "mini") return true;
  if (!isTauriRuntime()) return false;
  try {
    return getCurrentWindow().label === "mini";
  } catch {
    return false;
  }
}

function start() {
  const root = ReactDOM.createRoot(document.getElementById("root")!);
  if (detectMiniWindow()) {
    document.documentElement.classList.add("mini-mode");
    root.render(
      <React.StrictMode>
        <MiniPlayerApp />
      </React.StrictMode>
    );
    return;
  }
  const app = createCadenceApp();
  // Lets the screenshot and speed checks of the dev server reach the app; not in a build.
  if (import.meta.env.DEV) (window as unknown as { __cadence?: unknown }).__cadence = app;
  root.render(
    <React.StrictMode>
      <App app={app} />
    </React.StrictMode>
  );
}

start();

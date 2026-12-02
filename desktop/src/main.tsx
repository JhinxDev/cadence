import React from "react";
import ReactDOM from "react-dom/client";
import App from "./App";
import { MiniPlayerApp } from "./components/MiniPlayerApp";
import "./styles/cadence.css";

const isMiniWindow =
  typeof window !== "undefined" &&
  new URLSearchParams(window.location.search).get("window") === "mini";

if (isMiniWindow) {
  document.documentElement.classList.add("mini-mode");
}

ReactDOM.createRoot(document.getElementById("root")!).render(
  <React.StrictMode>
    {isMiniWindow ? <MiniPlayerApp /> : <App />}
  </React.StrictMode>
);

/* A menu is put together when it opens, not for every row on the way. */
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import App from "../App";
import type { CrossfadeAudioEngine } from "../audio/crossfadeEngine";
import { collectionMenu, trackMenu } from "../components/menus/actions";
import { createCadenceApp } from "../state/app";
import { FakeEngine } from "./helpers";

vi.mock("../components/menus/actions", async (original) => {
  const real = await original<typeof import("../components/menus/actions")>();
  return { ...real, trackMenu: vi.fn(real.trackMenu), collectionMenu: vi.fn(real.collectionMenu) };
});

beforeEach(() => {
  localStorage.clear();
  vi.stubGlobal("fetch", vi.fn(async () => new Response("", { status: 404 })));
});
afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

describe("menus of rows and covers", () => {
  it("are built only when they open", () => {
    const app = createCadenceApp({
      playback: { createEngine: (callbacks) => new FakeEngine(callbacks, { now: 0 }) as unknown as CrossfadeAudioEngine },
    });
    render(<App app={app} />);
    act(() => app.loadDemoSession());

    act(() => app.router.navigate({ view: "library" }, { state: { tab: "songs" } }));
    const rows = screen.getByRole("grid", { name: "All songs" }).querySelectorAll("[data-position]");
    expect(rows.length).toBeGreaterThan(5);
    expect(trackMenu).not.toHaveBeenCalled();
    fireEvent.contextMenu(rows[2], { button: 2 });
    expect(trackMenu).toHaveBeenCalledTimes(1);

    act(() => app.router.navigate({ view: "library" }, { state: { tab: "albums" } }));
    const cards = document.querySelectorAll(".card");
    expect(cards.length).toBeGreaterThan(5);
    expect(collectionMenu).not.toHaveBeenCalled();
    fireEvent.contextMenu(cards[1], { button: 2 });
    expect(collectionMenu).toHaveBeenCalledTimes(1);
  });
});

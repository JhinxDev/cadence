import { render, screen, cleanup, act } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { CrossfadeAudioEngine } from "../audio/crossfadeEngine";
import { scopedKey, STORAGE_KEYS } from "../lib/storage";
import { createCadenceApp } from "../state/app";
import { CadenceProvider, usePlayback, usePlaybackProgress, useRouter } from "../state/CadenceContext";
import { FakeEngine, jsonResponse, tracks } from "./helpers";

beforeEach(() => {
  localStorage.clear();
  vi.stubGlobal("fetch", vi.fn(async () => new Response("", { status: 404 })));
});
afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

const press = (init: KeyboardEventInit) => window.dispatchEvent(new KeyboardEvent("keydown", { bubbles: true, ...init }));
const mouse = (type: string, button: number) => {
  const event = new MouseEvent(type, { button, bubbles: true, cancelable: true });
  window.dispatchEvent(event);
  return event;
};

describe("app shortcuts", () => {
  it("goes back and forward with Alt+arrows and the mouse side buttons", () => {
    const app = createCadenceApp();
    const stop = app.start();
    app.router.navigate({ view: "library" });
    app.router.navigate({ view: "search" });
    const view = () => app.router.store.get().route.view;

    press({ key: "ArrowLeft", altKey: true });
    expect(view()).toBe("library");
    press({ key: "ArrowRight", altKey: true });
    expect(view()).toBe("search");

    expect(mouse("mousedown", 3).defaultPrevented).toBe(true);
    mouse("mouseup", 3);
    expect(view()).toBe("library");
    mouse("mouseup", 4);
    expect(view()).toBe("search");
    stop();
  });
});

describe("signing out", () => {
  it("stops everything and keeps the queue for that account", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn(async (input: RequestInfo | URL) => {
        const url = String(input);
        if (url.includes("/rest/")) return jsonResponse({ "subsonic-response": { status: "ok" } });
        return new Response("", { status: 404 });
      })
    );
    let engine!: FakeEngine;
    const app = createCadenceApp({
      playback: {
        createEngine: (callbacks) => {
          engine = new FakeEngine(callbacks, { now: 0 });
          return engine as unknown as CrossfadeAudioEngine;
        },
      },
    });
    await app.signIn("https://music.test", "me", "pw");
    app.playback.playTracks(tracks("a", "b"), 1);
    const saved = scopedKey(STORAGE_KEYS.session, app.session.key!);
    app.signOut();

    expect(engine.track).toBeNull();
    expect(app.playback.state.get().queue.tracks).toEqual([]);
    expect(JSON.parse(localStorage.getItem(saved)!).currentIndex).toBe(1);

    await app.signIn("https://music.test", "me", "pw");
    expect(app.playback.state.get().currentTrack?.id).toBe("b");
    expect(engine.playing).toBe(false);
  });
});

describe("demo mode", () => {
  it("says it has no audio instead of claiming to be offline, and keeps the queue", () => {
    const app = createCadenceApp();
    app.loadDemoSession();
    const queued = app.playback.state.get().queue.tracks.length;
    app.playback.play();

    const state = app.playback.state.get();
    expect(state.problem?.message).toMatch(/^Demo Mode has no audio/);
    expect(state.isPlaying).toBe(false);
    expect(state.queue.tracks).toHaveLength(queued);
    expect(state.queue.currentIndex).toBe(0);
  });
});

describe("playback progress", () => {
  it("re-renders only the components that show it", async () => {
    const app = createCadenceApp();
    const renders = { page: 0, clock: 0 };
    function Page() {
      usePlayback();
      useRouter();
      renders.page += 1;
      return null;
    }
    function Clock() {
      const progress = usePlaybackProgress();
      renders.clock += 1;
      return <span>{Math.floor(progress.currentTime)}</span>;
    }
    render(
      <CadenceProvider app={app}>
        <Page />
        <Clock />
      </CadenceProvider>
    );
    act(() => {
      app.playback.playTracks(tracks("a"), 0);
    });
    const before = { ...renders };
    act(() => {
      app.playback.seek(12);
    });
    await act(async () => {});

    expect(screen.getByText("12")).toBeTruthy();
    expect(renders.clock).toBeGreaterThan(before.clock);
    expect(renders.page).toBe(before.page);
  });
});

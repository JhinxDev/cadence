/* Small rows ask for small covers, and fall back to the original. */
import { cleanup, fireEvent, render } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { Cover } from "../components/ui/Cover";
import { coverPixels, sizedCover } from "../lib/artwork";
import { createCadenceApp } from "../state/app";
import { CadenceProvider } from "../state/CadenceContext";
import { companionAccount } from "./helpers";

const deezer = "https://cdn-images.dzcdn.net/images/cover/abc/1000x1000-000000-80-0-0.jpg";

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
  localStorage.clear();
});

describe("cover addresses", () => {
  it("ask for about twice the shown size", () => {
    expect([coverPixels(32), coverPixels(56), coverPixels(200)]).toEqual([64, 128, 512]);
    expect(sizedCover(deezer, 64)).toBe(deezer.replace("1000x1000", "64x64"));
    expect(sizedCover("https://lh3.googleusercontent.com/a=w544-h544-l90-rj", 96)).toBe(
      "https://lh3.googleusercontent.com/a=w96-h96-l90-rj"
    );
    expect(sizedCover("https://srv.test/api/v1/artwork/al-1?size=500&token=t", 128)).toBe(
      "https://srv.test/api/v1/artwork/al-1?size=128&token=t"
    );
    expect(sizedCover("https://music.test/rest/getCoverArt.view?id=al-1&size=500", 64)).toBe(
      "https://music.test/rest/getCoverArt.view?id=al-1&size=64"
    );
  });

  it("are left alone when they are small already or say nothing about size", () => {
    const small = deezer.replace("1000x1000", "56x56");
    expect(sizedCover(small, 64)).toBe(small);
    expect(sizedCover("https://elsewhere.test/1000x1000-a.jpg", 64)).toBe("https://elsewhere.test/1000x1000-a.jpg");
    expect(sizedCover("data:image/svg+xml,abc", 64)).toBe("data:image/svg+xml,abc");
  });

  it("go back to the original when the small one fails", () => {
    vi.stubGlobal("fetch", vi.fn(async () => new Response("", { status: 404 })));
    const app = createCadenceApp();
    app.session.store.set({ account: companionAccount });
    const { container } = render(
      <CadenceProvider app={app}>
        <Cover src={deezer} size={32} />
      </CadenceProvider>
    );
    const picture = () => container.querySelector("img");

    expect(picture()!.getAttribute("src")).toBe(sizedCover(deezer, 64));
    fireEvent.error(picture()!);
    expect(picture()!.getAttribute("src")).toBe(deezer);
    fireEvent.error(picture()!);
    expect(picture()).toBeNull();
  });
});

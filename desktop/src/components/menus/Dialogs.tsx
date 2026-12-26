import React, { useEffect, useState } from "react";
import { fetchSongFile, type SongFile } from "../../api/subsonicClient";
import { useApp, useUiActions, useUiState, type DialogRequest } from "../../state/CadenceContext";
import type { Track } from "../../types/cadence";
import { plural } from "../../lib/format";
import { Button } from "../ui/Button";
import { Dialog } from "../ui/Dialog";

/** Deleting removes a file from the server's disk, so the dialog says which one. */
function DeleteTrackDialog({ track }: { track: Track }) {
  const app = useApp();
  const ui = useUiActions();
  const [file, setFile] = useState<Pick<SongFile, "path" | "title" | "artist" | "album"> | null>(null);
  const [failed, setFailed] = useState(false);
  const libraryId = app.actions.libraryId(track);
  // A saved catalog song is known by its library copy, so the dialog names that one.
  const mustLookUp = libraryId !== track.id;

  useEffect(() => {
    const account = app.session.account;
    if (!account) return;
    if (account.isDemo) {
      setFile({ ...track, path: `${track.artist}/${track.album}/${track.title}.flac` });
      return;
    }
    const request = new AbortController();
    fetchSongFile(account, libraryId, request.signal)
      .then((found) => {
        setFile(found);
        setFailed(!found);
      })
      .catch(() => {
        if (!request.signal.aborted) setFailed(true);
      });
    return () => request.abort();
  }, [app, track, libraryId]);
  const named = mustLookUp ? file : track;

  return (
    <Dialog title="Delete from library?" onClose={ui.cancelDelete}>
      <p>
        {named
          ? `${named.title} by ${named.artist}, from ${named.album}. The file is removed from the server and cannot be brought back.`
          : failed
            ? "The server didn't say which file this is, so it can't be deleted now."
            : "Looking up the file"}
      </p>
      {file ? <div className="dialog-file">{file.path}</div> : null}
      <div className="dialog-actions">
        <Button data-autofocus="" onClick={ui.cancelDelete}>
          Cancel
        </Button>
        <Button variant="danger" disabled={!named} onClick={() => void app.actions.confirmDelete(track)}>
          Delete file
        </Button>
      </div>
    </Dialog>
  );
}

function PlaylistDialog({ request }: { request: DialogRequest }) {
  const app = useApp();
  const ui = useUiActions();
  const [name, setName] = useState(request.kind === "rename-playlist" ? request.playlist.name : "");

  if (request.kind === "delete-playlist") {
    const { playlist } = request;
    const remove = () => {
      ui.closeDialog();
      const route = app.router.store.get().route;
      if (route.view === "playlist" && route.playlist.id === playlist.id) app.router.back();
      void app.library.deletePlaylist(playlist.id);
    };
    return (
      <Dialog title="Delete playlist?" onClose={ui.closeDialog}>
        <p>
          {playlist.name} with {plural(playlist.songCount, "song")} is deleted. The songs stay in your
          library.
        </p>
        <div className="dialog-actions">
          <Button data-autofocus="" onClick={ui.closeDialog}>
            Cancel
          </Button>
          <Button variant="danger" onClick={remove}>
            Delete playlist
          </Button>
        </div>
      </Dialog>
    );
  }

  const creating = request.kind === "new-playlist";
  const submit = (event: React.FormEvent) => {
    event.preventDefault();
    const value = name.trim();
    if (!value) return;
    ui.closeDialog();
    if (request.kind === "new-playlist") void app.library.createPlaylist(value, request.tracks);
    else void app.library.renamePlaylist(request.playlist.id, value);
  };

  return (
    <Dialog title={creating ? "New playlist" : "Rename playlist"} onClose={ui.closeDialog}>
      <form onSubmit={submit}>
        {creating && request.tracks.length ? <p>With {plural(request.tracks.length, "song")}.</p> : null}
        <input
          className="input"
          data-autofocus=""
          aria-label="Playlist name"
          placeholder="Playlist name"
          value={name}
          maxLength={120}
          onChange={(event) => setName(event.target.value)}
        />
        <div className="dialog-actions">
          <Button onClick={ui.closeDialog}>Cancel</Button>
          <Button variant="primary" type="submit" disabled={!name.trim()}>
            {creating ? "Create" : "Rename"}
          </Button>
        </div>
      </form>
    </Dialog>
  );
}

export function DialogHost() {
  const pending = useUiState((s) => s.trackPendingDeletion);
  const dialog = useUiState((s) => s.dialog);
  return (
    <>
      {pending ? <DeleteTrackDialog key={pending.id} track={pending} /> : null}
      {dialog ? <PlaylistDialog request={dialog} /> : null}
    </>
  );
}

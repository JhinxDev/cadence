import { useEffect, useRef } from "react";
import { useTrackActions, useUi } from "../state/CadenceContext";

export function ConfirmDeleteDialog() {
  const { trackPendingDeletion, cancelDeleteFromNavidrome } = useUi();
  const { confirmDeleteFromNavidrome } = useTrackActions();

  const dialogRef = useRef<HTMLDialogElement>(null);

  useEffect(() => {
    const dialog = dialogRef.current;
    if (!dialog) return;
    if (trackPendingDeletion && !dialog.open) {
      dialog.showModal();
    } else if (!trackPendingDeletion && dialog.open) {
      dialog.close();
    }
  }, [trackPendingDeletion]);

  return (
    <dialog
      ref={dialogRef}
      className="cadence-dialog"
      style={{ width: "min(440px, calc(100vw - 32px))" }}
      aria-labelledby="delete-track-title"
      {...({ closedby: "closerequest" } as Record<string, string>)}
      onClose={() => {
        if (!dialogRef.current) return;
        const val = dialogRef.current.returnValue;
        dialogRef.current.returnValue = "";
        if (val !== "confirm") {
          cancelDeleteFromNavidrome();
        }
      }}
    >
      <div className="dialog-head">
        <h1 id="delete-track-title">Delete from Navidrome?</h1>
      </div>

      <div className="dialog-body">
        <p style={{ margin: 0, color: "var(--ink-secondary)", lineHeight: 1.5, fontSize: 14 }}>
          {trackPendingDeletion
            ? `This permanently deletes "${trackPendingDeletion.title}" by ${trackPendingDeletion.artist} from your Navidrome music library and triggers a library rescan.`
            : ""}
        </p>
      </div>

      <form
        method="dialog"
        className="dialog-actions"
        onSubmit={(e) => {
          const submitter = (e.nativeEvent as SubmitEvent).submitter as HTMLButtonElement | null;
          if (submitter?.value === "confirm" && trackPendingDeletion) {
            void confirmDeleteFromNavidrome(trackPendingDeletion);
          } else {
            cancelDeleteFromNavidrome();
          }
        }}
      >
        <button type="submit" value="cancel" className="btn-glass" autoFocus>
          Cancel
        </button>
        <button type="submit" value="confirm" className="btn-danger">
          Delete File
        </button>
      </form>
    </dialog>
  );
}

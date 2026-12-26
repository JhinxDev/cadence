import React from "react";
import { CircleAlert, Info, X } from "lucide-react";
import { useUiActions, useUiState } from "../../state/CadenceContext";
import { Button, IconButton } from "./Button";

export function EmptyState({
  icon,
  title,
  children,
  action,
}: {
  icon?: React.ReactNode;
  title: string;
  children?: React.ReactNode;
  action?: React.ReactNode;
}) {
  return (
    <div className="empty">
      {icon}
      <h3>{title}</h3>
      {children ? <p>{children}</p> : null}
      {action}
    </div>
  );
}

/** One line that says what went wrong, with Retry. */
export function Notice({ children, onRetry, info }: { children: React.ReactNode; onRetry?: () => void; info?: boolean }) {
  const Icon = info ? Info : CircleAlert;
  return (
    <div className={`notice${info ? " is-info" : ""}`} role={info ? "status" : "alert"}>
      <Icon size={16} aria-hidden="true" />
      <span>{children}</span>
      {onRetry ? (
        <Button variant="ghost" small onClick={onRetry}>
          Retry
        </Button>
      ) : null}
    </div>
  );
}

export function ToastHost() {
  const toast = useUiState((s) => s.toast);
  const ui = useUiActions();
  return (
    <div className="toast-host" role="status" aria-live="polite">
      {toast ? (
        <div
          key={toast.id}
          className="toast"
          onPointerEnter={() => ui.holdToast(true)}
          onPointerLeave={() => ui.holdToast(false)}
          onFocus={() => ui.holdToast(true)}
          onBlur={() => ui.holdToast(false)}
        >
          <span>{toast.message}</span>
          {toast.action ? (
            <Button
              variant="ghost"
              small
              onClick={() => {
                toast.action?.run();
                ui.dismissToast();
              }}
            >
              {toast.action.label}
            </Button>
          ) : null}
          <IconButton label="Dismiss" onClick={ui.dismissToast}>
            <X size={16} />
          </IconButton>
        </div>
      ) : null}
    </div>
  );
}

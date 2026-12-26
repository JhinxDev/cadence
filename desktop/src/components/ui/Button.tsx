import React, { forwardRef } from "react";

type ButtonProps = React.ButtonHTMLAttributes<HTMLButtonElement> & {
  variant?: "primary" | "secondary" | "ghost" | "danger";
  small?: boolean;
};

export const Button = forwardRef<HTMLButtonElement, ButtonProps>(function Button(
  { variant = "secondary", small, className = "", type = "button", ...props },
  ref
) {
  return (
    <button
      ref={ref}
      type={type}
      className={`btn btn-${variant}${small ? " btn-small" : ""} ${className}`}
      {...props}
    />
  );
});

type IconButtonProps = React.ButtonHTMLAttributes<HTMLButtonElement> & {
  /** Read by screen readers and shown as the tooltip. */
  label: string;
};

export const IconButton = forwardRef<HTMLButtonElement, IconButtonProps>(function IconButton(
  { label, className = "", type = "button", children, ...props },
  ref
) {
  return (
    <button ref={ref} type={type} className={`icon-btn ${className}`} aria-label={label} data-tip={label} {...props}>
      {children}
    </button>
  );
});

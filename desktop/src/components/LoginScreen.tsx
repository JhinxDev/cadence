import React, { useEffect, useState } from "react";
import { CircleCheck, Eye, EyeOff, LoaderCircle, Server } from "lucide-react";
import { normalizeBaseUrl, probeServerMode, type ServerProbeResult } from "../api/cadenceClient";
import { useSession } from "../state/CadenceContext";
import { Button, IconButton } from "./ui/Button";
import { Notice } from "./ui/feedback";

const looksLikeAddress = (raw: string) => {
  const value = raw.trim();
  return value.length >= 4 && (value.includes(".") || value.includes(":") || /^localhost\b/i.test(value));
};

/** Says which kind of server answers at the typed address, shortly after typing stops. */
function useProbe(url: string) {
  const [state, setState] = useState<{ checking: boolean; result: ServerProbeResult | null }>({
    checking: false,
    result: null,
  });
  useEffect(() => {
    if (!looksLikeAddress(url)) {
      setState({ checking: false, result: null });
      return;
    }
    const request = new AbortController();
    const timer = setTimeout(async () => {
      setState({ checking: true, result: null });
      try {
        const result = await probeServerMode(normalizeBaseUrl(url), request.signal);
        if (!request.signal.aborted) setState({ checking: false, result });
      } catch {
        if (!request.signal.aborted) setState({ checking: false, result: null });
      }
    }, 450);
    return () => {
      clearTimeout(timer);
      request.abort();
    };
  }, [url]);
  return state;
}

function Probe({ url }: { url: string }) {
  const { checking, result } = useProbe(url);
  if (!checking && !result) return null;
  const [Icon, text] = checking
    ? [LoaderCircle, "Checking the server"]
    : result?.kind === "companion"
      ? [CircleCheck, "Cadence server found"]
      : result?.kind === "navidrome"
        ? [CircleCheck, `Navidrome server found${result.info.version ? `, version ${result.info.version}` : ""}`]
        : [Server, "No answer yet. Check the address, or try to sign in."];
  return (
    <p className="probe" role="status">
      <Icon size={14} aria-hidden="true" className={checking ? "spinner" : ""} />
      {text}
    </p>
  );
}

export function LoginScreen() {
  const { signIn, loadDemoSession, isCheckingAuth, authError } = useSession();
  const [serverUrl, setServerUrl] = useState("");
  const [username, setUsername] = useState("");
  const [password, setPassword] = useState("");
  const [showPassword, setShowPassword] = useState(false);

  const submit = (event: React.FormEvent) => {
    event.preventDefault();
    if (serverUrl.trim() && username.trim()) void signIn(serverUrl, username, password);
  };

  return (
    <main className="login" data-scroll="">
      <form className="login-form" onSubmit={submit}>
        <img src="/cadence-icon.png" alt="" width={72} height={72} className="login-icon" />
        <h1>Sign in to Cadence</h1>
        <p className="muted">Use the address and account of your Cadence or Navidrome server.</p>

        <label>
          <span>Server address</span>
          <input
            className="input"
            name="serverUrl"
            inputMode="url"
            autoComplete="url"
            autoCapitalize="none"
            spellCheck={false}
            required
            placeholder="https://music.example.com"
            value={serverUrl}
            onChange={(e) => setServerUrl(e.target.value)}
          />
        </label>
        <Probe url={serverUrl} />

        <label>
          <span>Username</span>
          <input
            className="input"
            name="username"
            autoComplete="username"
            autoCapitalize="none"
            spellCheck={false}
            required
            value={username}
            onChange={(e) => setUsername(e.target.value)}
          />
        </label>

        <div className="login-password">
          <label>
            <span>Password</span>
            <input
              className="input"
              name="password"
              type={showPassword ? "text" : "password"}
              autoComplete="current-password"
              value={password}
              onChange={(e) => setPassword(e.target.value)}
            />
          </label>
          <IconButton
            label={showPassword ? "Hide password" : "Show password"}
            aria-pressed={showPassword}
            onClick={() => setShowPassword((v) => !v)}
          >
            {showPassword ? <EyeOff size={16} /> : <Eye size={16} />}
          </IconButton>
        </div>

        {authError ? <Notice>{authError}</Notice> : null}

        <Button variant="primary" type="submit" disabled={isCheckingAuth}>
          {isCheckingAuth ? "Signing in" : "Sign in"}
        </Button>

        <div className="login-demo">
          <Button onClick={loadDemoSession}>Try demo mode</Button>
          <p className="faint">Look around with made-up music. Nothing is sent anywhere.</p>
        </div>
      </form>
    </main>
  );
}

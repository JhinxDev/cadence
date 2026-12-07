import { CheckCircle2, Eye, EyeOff, Loader2, Radio, Server, Sparkles } from "lucide-react";
import { useCallback, useEffect, useRef, useState } from "react";
import { normalizeBaseUrl, probeServerMode, type ServerProbeResult } from "../api/cadenceClient";
import { useCadence } from "../state/CadenceContext";

function looksProbeableUrl(raw: string): boolean {
  const trimmed = raw.trim();
  if (trimmed.length < 4) return false;
  return trimmed.includes(".") || trimmed.includes(":") || /^localhost\b/i.test(trimmed);
}

export function LoginScreen() {
  const { signIn, loadDemoSession, isCheckingAuth, authError } = useCadence();
  const [serverUrl, setServerUrl] = useState("");
  const [username, setUsername] = useState("");
  const [password, setPassword] = useState("");
  const [showPassword, setShowPassword] = useState(false);
  const [isProbing, setIsProbing] = useState(false);
  const [probeResult, setProbeResult] = useState<ServerProbeResult | null>(null);
  const probeAbortRef = useRef<AbortController | null>(null);
  const lastProbedUrlRef = useRef<string>("");

  const runProbe = useCallback(async (rawUrl: string, force = false) => {
    if (!looksProbeableUrl(rawUrl)) {
      probeAbortRef.current?.abort();
      lastProbedUrlRef.current = "";
      setIsProbing(false);
      setProbeResult(null);
      return;
    }
    const normalized = normalizeBaseUrl(rawUrl);
    if (!normalized) return;
    if (!force && lastProbedUrlRef.current === normalized) return;

    probeAbortRef.current?.abort();
    const controller = new AbortController();
    probeAbortRef.current = controller;
    lastProbedUrlRef.current = normalized;
    setIsProbing(true);

    try {
      const result = await probeServerMode(normalized, controller.signal);
      if (!controller.signal.aborted) {
        setProbeResult(result);
      }
    } finally {
      if (!controller.signal.aborted) {
        setIsProbing(false);
      }
    }
  }, []);

  useEffect(() => {
    if (!looksProbeableUrl(serverUrl)) {
      probeAbortRef.current?.abort();
      lastProbedUrlRef.current = "";
      setIsProbing(false);
      setProbeResult(null);
      return;
    }
    const timer = window.setTimeout(() => {
      void runProbe(serverUrl, false);
    }, 450);
    return () => {
      window.clearTimeout(timer);
    };
  }, [runProbe, serverUrl]);

  useEffect(() => {
    return () => {
      probeAbortRef.current?.abort();
    };
  }, []);

  const handleSubmit = (e: React.FormEvent) => {
    e.preventDefault();
    if (!serverUrl.trim() || !username.trim()) return;
    void signIn(serverUrl, username, password);
  };

  return (
    <main className="login-screen cadence-scroll">
      <div className="login-layout">
        <form className="login-card" onSubmit={handleSubmit}>
          <div className="brand-lockup">
            <img src="/cadence-icon.png" alt="Cadence" />
            <div>
              <h1 style={{ margin: 0, fontSize: 22, fontWeight: 800, letterSpacing: -0.4 }}>
                Cadence
              </h1>
              <div style={{ fontSize: 12, color: "var(--ink-secondary)" }}>
                Self-hosted listening, crossfade, and music discovery
              </div>
            </div>
          </div>

          <div className="field">
            <label htmlFor="cadence-server-url">Server URL (Navidrome or Cadence Companion)</label>
            <input
              id="cadence-server-url"
              name="serverUrl"
              type="text"
              inputMode="url"
              autoComplete="url"
              autoCapitalize="none"
              autoCorrect="off"
              spellCheck={false}
              enterKeyHint="next"
              required
              placeholder="https://music.example.com or http://192.168.1.50:4533"
              value={serverUrl}
              onChange={(e) => setServerUrl(e.target.value)}
              onBlur={() => void runProbe(serverUrl, true)}
            />
            {(isProbing || probeResult) && (
              <div
                className={`probe-pill ${
                  isProbing
                    ? "checking"
                    : probeResult?.kind === "companion"
                      ? "companion"
                      : probeResult?.kind === "navidrome"
                        ? "navidrome"
                        : "muted"
                }`}
                role="status"
                aria-live="polite"
              >
                {isProbing ? (
                  <>
                    <Loader2 size={13} className="spin" aria-hidden="true" />
                    <span>Checking server capabilities...</span>
                  </>
                ) : probeResult?.kind === "companion" ? (
                  <>
                    <Sparkles size={13} aria-hidden="true" />
                    <span>
                      {probeResult.capabilities.full_discovery_streaming
                        ? "Cadence Companion detected (Full Discovery + Navidrome Save)"
                        : "Cadence Companion detected (Discovery Previews + Library)"}
                    </span>
                  </>
                ) : probeResult?.kind === "navidrome" ? (
                  <>
                    <CheckCircle2 size={13} aria-hidden="true" />
                    <span>
                      Direct Navidrome / OpenSubsonic server detected
                      {probeResult.info.version ? ` (v${probeResult.info.version})` : ""}
                    </span>
                  </>
                ) : (
                  <>
                    <Server size={13} aria-hidden="true" />
                    <span>No live probe response yet. Verify URL or connect to test.</span>
                  </>
                )}
              </div>
            )}
          </div>

          <div className="field">
            <label htmlFor="cadence-username">Username</label>
            <input
              id="cadence-username"
              name="username"
              type="text"
              required
              autoComplete="username"
              autoCapitalize="none"
              autoCorrect="off"
              spellCheck={false}
              enterKeyHint="next"
              placeholder="Navidrome username"
              value={username}
              onChange={(e) => setUsername(e.target.value)}
            />
          </div>

          <div className="field">
            <label htmlFor="cadence-password">Password</label>
            <div className="password-input-wrap">
              <input
                id="cadence-password"
                name="password"
                type={showPassword ? "text" : "password"}
                autoComplete="current-password"
                enterKeyHint="done"
                placeholder="Navidrome password"
                value={password}
                onChange={(e) => setPassword(e.target.value)}
              />
              <button
                type="button"
                className="icon-btn password-toggle-btn"
                aria-label={showPassword ? "Hide password" : "Show password"}
                aria-pressed={showPassword}
                onClick={() => setShowPassword((v) => !v)}
              >
                {showPassword ? <EyeOff size={15} /> : <Eye size={15} />}
              </button>
            </div>
          </div>

          {authError && (
            <div className="login-error-banner" role="alert">
              {authError}
            </div>
          )}

          <button
            type="submit"
            className="btn-primary"
            style={{ justifyContent: "center", width: "100%", padding: "11px 18px" }}
            disabled={isCheckingAuth}
          >
            {isCheckingAuth ? "Connecting..." : "Connect to Server"}
          </button>

          <div className="demo-cta-wrap">
            <button
              type="button"
              className="btn-glass demo-cta-btn"
              onClick={loadDemoSession}
            >
              <Radio size={15} />
              Try Demo Mode
            </button>
            <span className="demo-cta-note">
              Explore the full interface offline with sample library and discovery tracks
            </span>
          </div>

          <div className="login-modes-panel" aria-label="Connection modes">
            <div className="kicker">HOW CADENCE CONNECTS</div>
            <div className="login-modes-grid">
              <div className="login-mode-item">
                <div className="login-mode-head">
                  <span className="mode-dot direct" aria-hidden="true" />
                  <strong>Direct Navidrome</strong>
                </div>
                <p>
                  Connect straight to any Navidrome or OpenSubsonic URL. Stream your library, playlists, albums, library radio, Windows offline cache, and crossfade with no extra server.
                </p>
              </div>
              <div className="login-mode-item">
                <div className="login-mode-head">
                  <span className="mode-dot companion" aria-hidden="true" />
                  <strong>Cadence Companion (Optional)</strong>
                </div>
                <p>
                  Point to your Cadence Companion server to add vibe-aware Home feeds, external artist and song discovery mixes, synced lyrics, and one-click Navidrome saving.
                </p>
              </div>
            </div>
          </div>
        </form>
      </div>
    </main>
  );
}

import { useState } from "react";
import { useCadence } from "../state/CadenceContext";

export function LoginScreen() {
  const { signIn, loadDemoSession, isCheckingAuth, authError } = useCadence();
  const [serverUrl, setServerUrl] = useState("");
  const [username, setUsername] = useState("");
  const [password, setPassword] = useState("");

  const handleSubmit = (e: React.FormEvent) => {
    e.preventDefault();
    if (!serverUrl.trim() || !username.trim()) return;
    void signIn(serverUrl, username, password);
  };

  return (
    <main className="login-screen">
      <form className="login-card" onSubmit={handleSubmit}>
        <div className="brand-lockup" style={{ marginBottom: 4 }}>
          <img src="/cadence-icon.png" alt="Cadence" style={{ width: 40, height: 40 }} />
          <div>
            <div style={{ fontSize: 22, fontWeight: 800, letterSpacing: -0.4 }}>Cadence</div>
            <div style={{ fontSize: 12, color: "var(--ink-secondary)" }}>
              YouTube Music experience for your Navidrome library
            </div>
          </div>
        </div>

        <div className="field">
          <label htmlFor="cadence-server-url">Cadence Companion or Navidrome URL</label>
          <input
            id="cadence-server-url"
            type="url"
            required
            placeholder="https://music.example.com"
            value={serverUrl}
            onChange={(e) => setServerUrl(e.target.value)}
          />
        </div>

        <div className="field">
          <label htmlFor="cadence-username">Username</label>
          <input
            id="cadence-username"
            type="text"
            required
            autoComplete="username"
            placeholder="Navidrome username"
            value={username}
            onChange={(e) => setUsername(e.target.value)}
          />
        </div>

        <div className="field">
          <label htmlFor="cadence-password">Password</label>
          <input
            id="cadence-password"
            type="password"
            autoComplete="current-password"
            placeholder="Navidrome password"
            value={password}
            onChange={(e) => setPassword(e.target.value)}
          />
        </div>

        {authError && (
          <div
            role="alert"
            style={{
              padding: "9px 12px",
              borderRadius: 10,
              background: "rgba(225, 29, 72, 0.16)",
              border: "1px solid rgba(251, 113, 133, 0.35)",
              color: "#fda4af",
              fontSize: 13,
            }}
          >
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

        <button
          type="button"
          className="btn-glass"
          style={{ justifyContent: "center", width: "100%" }}
          onClick={loadDemoSession}
        >
          Try Demo Mode
        </button>
      </form>
    </main>
  );
}

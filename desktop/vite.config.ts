import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

export default defineConfig({
  plugins: [react()],
  clearScreen: false,
  server: {
    port: 1420,
    strictPort: true,
  },
  build: {
    target: "esnext",
    rollupOptions: {
      // React changes rarely; keeping it apart keeps the app's own file small.
      output: { manualChunks: { react: ["react", "react-dom", "react-dom/client"] } },
    },
  },
});

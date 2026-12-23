# VibeMonitoring landing page

This is a static site. Open `public/index.html` directly or use the Firebase Hosting emulator from this directory.

```sh
firebase emulators:start --only hosting --project demo-vibe-monitoring
```

Open [the local preview](http://127.0.0.1:5794). English is the default, with Russian for Russian browser locales and a manual language switch. All styles, scripts and images are local. There are no package installs, lint steps, analytics or Firebase project credentials in this directory.

The download and release links point to the published 0.3.24 Apple silicon DMG. The hero shows the development preview for 0.4. Use only synthetic examples for the screenshots. The app renders them via `--render-return-demo`, `--render-dashboard-demo`, `--render-usage-demo` and `--render-worktrees-demo`, each followed by an output path. Update the version, FAQ, source links, screenshots and download together when a new release is available.

The included Firebase config serves only `public/` and denies script-initiated network requests. Hosting has no project binding. Deployment is separate from previewing and packaging.

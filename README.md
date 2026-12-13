# Hangar

A Mac app that holds every game, app and experiment from [gzowo.fun](https://gzowo.fun) and runs them offline.

- Opens to a launcher in the style of Apogee: the focused project fills the top, everything else sits below by category, with search and recently played.
- Games run inside the app window (WebKit), or in your browser with "Open in browser".
- **Update** downloads the live version of each project from its GitHub Pages branch (sparse, blobless git clone without the `vX.Y` snapshot folders) and caches the CDN libraries it uses (three.js, Rapier, Firebase SDK, Google Fonts...).
- Each project is served by a small loopback HTTP server on its own port (`localhost:47801+`), so saves in `localStorage` stay separate per game. CDN URLs in HTML/JS/CSS are rewritten on the fly to `/_cdn/<host>/...`, served from the cache, fetched and stored on first use when online.
- Multiplayer, leaderboards and AI features still need internet; the game itself loads without it.

## Build

```
./build.sh                 # builds build/Hangar.app and installs it to /Applications
NO_INSTALL=1 ./build.sh    # build only
```

Swift 6 toolchain, macOS 14+. The menu music (`web/assets/music/menu.m4a`) is not in the repo.

## Data

`~/Library/Application Support/Hangar/`: `games/<slug>` (git checkouts), `cdn/` (cached libraries), `catalog/` (projects.json and covers), `state.json` (ports, versions, last played).

`Hangar --update` runs the same update without a window.

## Test hooks

`HANGAR_DEBUG=<dir>` turns on file-based hooks (console log, `cmd.js`, `shot`, `launch`, `back`, `update`, `quit`), with a non-persistent web store and muted audio. `HANGAR_OFFLINE=1` blocks every request outside localhost, `HANGAR_PORT_OFFSET`, `HANGAR_HOME`, `HANGAR_WINDOW=x,y,w,h` and `HANGAR_ONLY=slug,slug` help testing next to a running copy.

Sounds made with earshot.

# Patina

Patina is a location-based social app where posts are pinned to the GPS coordinates they
were written at, and are only readable when you're physically near them. Posts are traces
left in a place for whoever comes next: within 500 m of a post's pin you can read it in
full; beyond that the map shows only that activity exists — clusters and presence, never
content. Discovering something means actually going there.

This repository is the **Flutter mobile client** (iOS + Android). It talks to a separate
Rust/Axum REST backend (hosted — you don't need to run it).

## The idea

- **500 m readable radius** — a post's content is only served within 500 m of where it was
  created. Enforced server-side on every read.
- **Far field** — beyond the readable radius the map shows aggregate activity per area
  (clusters, counts), never content.
- **Pinned for good** — a post's location is fixed at creation; the post lives where it
  was written.
- **Author bypass** — your own posts are always readable, from anywhere.

## Features (MVP)

- Map of nearby posts, clustered by proximity; tap a cluster to drill into it
- Full post content in range: text and photo posts, flat comments, up/down voting
- Create posts pinned to a chosen spot near your location, with in-app camera capture;
  drafts
- Feed filtering and sorting (score/recency, time windows)
- Profiles and friends
- Username/email/password accounts with JWT auth

## Stack

- **Flutter** (Dart SDK `^3.12`)
- **Riverpod** — state management
- **map-patina** — in-house Rust/wgpu map renderer (MapTiler vector tiles), embedded
  over FFI via its Dart package (`../map-patina/dart`, a path dependency — the sibling
  repo must be checked out next to this one)
- Pure-Dart engines for clustering (kd-tree, Voronoi cells, convex hulls — run in a
  worker isolate) and marker geometry (camera projection, frame solving, culling), over
  a custom binary wire format
- **H3** — geospatial cell bucketing
- **Dio** — HTTP client
- **geolocator** — GPS position stream
- **camerawesome** / **image_picker** — capture and gallery
- **flutter_secure_storage** — JWT persistence
- **flutter_dotenv** — environment config

## Getting it running

### Prerequisites

- Flutter SDK, stable channel (developed against 3.44.x; Dart `^3.12`)
- The `map-patina` repo checked out as a sibling directory (`../map-patina`) — the map
  renderer is a path dependency and the app won't resolve packages without it
- iOS: Xcode + an iOS Simulator or device. Android: **prefer a physical device** — the
  emulator's GPU translation choked on the previous map renderer (constant ANRs); not
  yet re-judged against the current engine.
- A MapTiler API key

### 1. Environment

```bash
cp .env.example .env
```

Then fill in `MAPTILER_API_KEY`. The defaults point `API_BASE_URL` at the hosted backend.

### 2. Dependencies

```bash
flutter pub get
```

### 3. Run

```bash
flutter run
```

### First run

- Grant location permission — everything is keyed on where you are; the app is a blank
  map without it.
- You'll only see posts that exist near your location. For testing, tell me roughly where
  you are and I'll seed your area with data beforehand.
- Sign up in-app, dont use important info.

## Project structure

```
lib/
  app/        Entry point and app shell wiring.
  core/       Shared kernel. engines/ (clustering + marker/camera geometry — pure Dart,
              no Flutter imports), codec/ (binary /map wire decoders), plus auth,
              navigation (panel stack), network, filter, location, media, models,
              stats, utils.
  features/   Feature slices: map, posts, profile, social, auth, camera.
```

Tests mirror `lib/` under `test/`. `integration_test/` holds on-device harnesses
(screenshot and perf rigs) — not part of the normal test run.

## Backend

A separate Rust/Axum REST API (hosted) provides auth, the binary map/delta/stats
endpoints, posts, comments, voting, and profiles. Auth is a JWT bearer token in the
`Authorization` header. The live API spec is served at `/api.json` on the API host.

## License

TODO

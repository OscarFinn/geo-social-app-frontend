# Patina

Part of **Patina**: [app](https://github.com/OscarFinn/geo-social-app-frontend) · [backend](https://github.com/OscarFinn/geo-social-app-backend) · [map renderer](https://github.com/OscarFinn/map-patina)

Patina is a location-based social app where posts are pinned to the GPS coordinates they were written at, and are only readable when you're physically near them. Posts are traces left in a place for whoever comes next: within 500 m of a post's pin you can read it in full; beyond that the map only hints at where activity is, never showing content. 

Discovering something means actually going there.

This repository is the **Flutter mobile client** (iOS + Android). It talks to a separate
Rust/Axum REST backend (hosted — you don't need to run it).

## The idea

- **Near (0–500 m)** — a post's content is only served within 500 m of where it was created. Enforced server-side on every read.
- **Far (beyond 500 m)** — no content, the map is recoloured using the backend's patina value, giving clues about where posts are and direction to your exploration.
- **Pinned for good** — a post's location is fixed at creation; the post lives where it was written and others must be close by to see it. 

## In action

<table>
  <tr>
    <td width="33%"><video src="https://github.com/user-attachments/assets/f4d46441-1102-48cd-b85c-901440f1321f"  controls></video></td>
    <td width="33%"><video src="https://github.com/user-attachments/assets/0956a4f5-2240-4693-8f20-841750acaa58"  controls></video></td>
    <td width="33%"><video src="https://github.com/user-attachments/assets/164f15e4-a9cb-4661-b675-6e324c1cb08e"  controls></video></td>
  </tr>
  <tr>
    <td align="center">Initial content load</td>
    <td align="center">Pinning a post to the map</td>
    <td align="center">Swapping between local clusters</td>
  </tr>
  <tr>
    <td><video src="https://github.com/user-attachments/assets/7d157e1a-166c-48e1-88ae-1f2af537fe4c" width="250" controls></video></td>
    <td><video src="https://github.com/user-attachments/assets/7315572d-fe2c-45f6-bd95-704d41b899c6" width="250" controls></video></td>
  </tr>
  <tr>
    <td align="center">Areas outside of the near range show content density with map recolour</td>
    <td align="center">Clusters live update on zoom in/out</td>
  </tr>
</table>

## Features

- **Map** — nearby posts clustered by proximity, with preview cards on the map; tap a
  cluster to fly into it and page through its posts
- **Posts** — text and photo posts, flat comments, up/down voting
- **Posting** — place a pin near where you are, take photos with the in-app camera,
  save drafts, and choose who sees it: public, friends, or only you. Visibility can be
  changed after publishing.
- **Recently deleted** — deleted posts can be restored
- **Filters** — by people (everyone, mine, friends) and by time (a date range, a time of
  year, or a time of day); sort clusters by score or by newest
- **Friends** — friend requests, a friends list, user search and profiles
- **Guest browsing** — explore the map without an account; sign-up appears when you try
  to act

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
- **go_router** — navigation
- **freezed** / **json_serializable** — immutable models and JSON
- **flutter_image_compress** — photos resized and encoded to WebP before upload
- **cached_network_image** — image caching

## Getting it running

Android and iOS test builds are available on request.

Running it needs a MapTiler key, the hosted backend, and map-patina checked out alongside.
The clips above show it working.

### Prerequisites

- Flutter SDK, stable channel (developed against 3.44.x; Dart `^3.12`)
- The `map-patina` repo checked out as a sibling directory (`../map-patina`) — the map
  renderer is a path dependency and the app won't resolve packages without it
- iOS: Xcode + an iOS Simulator or device. Android: a physical device.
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
- You'll only see posts that exist near your location.

## Project structure

```
lib/
  app/        Entry point and app shell wiring.
  core/       Shared kernel. engines/ (clustering + marker/camera geometry — pure Dart,
              no Flutter imports), codec/ (binary /map wire decoders), observability/
              (profiling and fault logging), plus auth, navigation (panel stack),
              network, filter, location, media, models, stats, utils, widgets.
  features/   Feature slices: map, posts, profile, social, auth, camera.
```

Tests mirror `lib/` under `test/`. `integration_test/` holds on-device harnesses
(screenshot and perf rigs) — not part of the normal test run.

## Backend

A separate Rust/Axum REST API (hosted) provides auth, the binary map endpoints, posts,
comments, voting, friends, profiles and media uploads.

## License

Copyright © 2026 Oscar Finn. All rights reserved.

This code is public for portfolio viewing only. No license is granted to use, copy,
modify, or distribute it.

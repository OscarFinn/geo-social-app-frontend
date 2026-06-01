# geo-social

A location-based social app where posts are **pinned to GPS coordinates** and only readable when
you're physically near them. Within 500m of a post you can read it in full; beyond that you can see
that activity *exists* (presence dots and clusters) but not its content — so discovering posts means
physically moving toward them.

This repository is the **Flutter mobile client** (iOS + Android). It talks to a separate Rust/Axum
REST backend.

## Core concept

- **500m readable radius** — a post's full content is only visible within 500m of where it was
  created. Enforced server-side on every read.
- **Discovery layer** — beyond 500m (out to ~5km) the map shows aggregate presence only (counts per
  area), never content.
- **Author bypass** — you can always read your own posts from anywhere.
- **Immutable posts** — body and location are fixed at creation; posts can be soft-deleted (30-day
  recovery) but not edited.

## Features (MVP)

- Map view of nearby posts with full content within range
- Discovery clusters beyond the readable radius
- Create posts with text and images, pinned to your current GPS location
- Flat comments and up/down voting
- Time-based feed filtering (all-time, today, this week/month/year, month picker)
- Username/email/password accounts with JWT auth

## Stack

- **Flutter** (Dart SDK `^3.12`)
- **Riverpod** — state management
- **go_router** — navigation with auth-gated redirects
- **Dio** — HTTP client
- **MapLibre GL** — vector map rendering (MapTiler tiles)
- **H3** — geospatial cell bucketing for viewport culling and clustering
- **geolocator** — GPS position stream
- **image_picker** — post images
- **flutter_secure_storage** — JWT persistence
- **flutter_dotenv** — environment config

## Getting started

### Prerequisites

- Flutter SDK (stable channel; developed against 3.44.x)
- An iOS Simulator / Android emulator or a physical device
- A running instance of the [backend API](#backend) (defaults to `http://localhost:3000`)
- A [MapTiler](https://www.maptiler.com/) API key for map tiles

### 1. Configure environment

Create a `.env` file in the project root:

```env
API_BASE_URL=http://localhost:3000
MAPTILER_API_KEY=your_maptiler_key_here
```

> `.env` is gitignored — never commit your keys.

### 2. Install dependencies

```bash
flutter pub get
```

### 3. Run

```bash
flutter run
```

To measure performance, run in profile mode (debug-mode numbers are not representative):

```bash
flutter run --profile
```

## Testing

```bash
flutter test
```

Provider tests fake the network through `*Api` abstraction providers; widget tests cover the auth,
map, create-post, and card-stack flows.

## Project structure

```
lib/
  api/        Thin Dio wrappers, one file per resource (auth, posts, comments, me).
              client.dart holds the shared Dio instance + auth interceptor.
  models/     Plain Dart data classes (hand-written fromJson).
  providers/  Riverpod providers. AsyncNotifier families keyed on records
              (FeedKey/MapPostsKey/DiscoveryKey) drive viewport/filter-scoped fetches;
              postStatsProvider is a shared vote/stats cache seeded from feed/map/profile loads.
  screens/    Full-page widgets (auth/, map/, post/, filter/).
  widgets/    Reusable UI (post card, card stack, content panel, list items).
  utils/      H3 helpers, geo and time formatting.
```

## Backend

The client expects a Rust/Axum REST API providing auth, posts (with H3-bucketed map/feed/discovery
endpoints), comments, voting, and profile endpoints. Auth is a JWT bearer token (7-day expiry) sent
in the `Authorization` header. Point the client at it via `API_BASE_URL`.

## License

TODO

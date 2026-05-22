Frontend
React Native mobile app for a location-based social platform. Posts are pinned to GPS coordinates and only visible to users within 500m of where they were created. Beyond that radius, users can see that posts exist but cannot read them — encouraging physical movement to discover content.
Core features (MVP)

Map view showing nearby posts within 500m, full content readable
Discovery layer beyond 500m showing post presence only (dots/clusters, no content)
Create posts with text and images, pinned to current GPS location
Flat comments and up/down voting on posts
Time-based feed filtering with presets ("this time last year" etc.)
Basic account system (username/email/password)

Stack

React Native but open to other options
Backend: Rust/Axum REST API
Auth: JWT

# Backend API — geo-social app (MVP 1)

**Base URL**: `http://localhost:3000` (local dev)
**Auth**: Bearer token in `Authorization` header. JWT issued at login, valid 7 days.
**All errors**: `{ "error": "message" }` + appropriate HTTP status.

---

## Auth

### `POST /auth/register`

No auth required.

```json
// Request
{ "username": "alice", "email": "alice@example.com", "password": "secret123" }

// Response 200
{ "token": "<jwt>" }
```

### `POST /auth/login`

No auth required.

```json
// Request
{ "email": "alice@example.com", "password": "secret123" }

// Response 200
{ "token": "<jwt>" }
```

---

## Posts

### `POST /posts`

Auth required. Creates a post at a GPS point. `media_urls` is a list of pre-uploaded image URLs (can be empty).

```json
// Request
{ "body": "hello world", "lat": 51.5074, "lng": -0.1278, "media_urls": ["https://..."] }

// Response 200
{ "id": "<uuid>" }
```

### `GET /posts/map`

Auth required. Returns one slim tile per H3 hex in the viewport that has accessible posts. The client sends the H3 cell IDs it can see; the server filters to only those with posts within 500m of the user.

Query params:

- `resolution` — H3 resolution, 11–14
- `cells` — comma-separated H3 cell ID strings from the viewport
- `lat`, `lng` — user's current position
- `from`, `to` — optional ISO 8601 date range
- `months` — optional comma-separated month numbers e.g. `6,7,8`
- `sort` — `score` (default) or `new`

```json
// Response 200 — array, one entry per hex that has accessible posts
[
  {
    "cell_id": "8b1fb4666b6ffff",
    "resolution": 12,
    "post_count": 7,
    "top_post_id": "<uuid>",
    "top_post_image": "https://..." // null for text-only posts
  }
]
```

**UI note**: use `post_count` to tier display — high-count hexes show the thumbnail, low-count hexes show a count badge only.

### `GET /posts/feed`

Auth required. Returns full posts for a single H3 cell (list/feed view). Works at any resolution (r11–r14). ST_DWithin enforces 500m — posts outside that radius are excluded.

Query params:

- `resolution`, `cell` — which hex to fetch
- `lat`, `lng` — user's current position (for proximity enforcement)
- `from`, `to`, `months` — same as map
- `sort` — `score` or `new`
- `limit` (default 50), `offset` (default 0) — pagination

```json
// Response 200
[
  {
    "id": "<uuid>",
    "user_id": "<uuid>",
    "username": "alice",
    "body": "hello world",
    "lat": 51.5074,
    "lng": -0.1278,
    "upvotes": 3,
    "downvotes": 0,
    "created_at": "2026-05-22T10:00:00Z",
    "media_urls": ["https://..."]
  }
]
```

### `GET /posts/discovery`

Auth required. Returns aggregate hex clusters beyond the 500m readable zone, out to ~5km. No post content — just presence data so the UI can show that activity exists.

Query params: `lat`, `lng`, `from`, `to`, `months`

```json
// Response 200
[{ "h3_r11": "871fb4666ffffff", "post_count": 42 }]
```

### `GET /posts/{id}?lat=&lng=`

Auth required. Returns a single full post. Returns 403 if caller is more than 500m from the post — **except** if the caller is the post author (authors can read their own posts from anywhere). Returns 404 if not found or soft-deleted.

Response shape: same as a single item from `/posts/feed`.

### `DELETE /posts/{id}`

Auth required, must be post owner. Soft-deletes the post (hidden from all reads, 30-day recovery window). Idempotent.

```json
{ "ok": true }
```

### `POST /posts/{id}/restore`

Auth required, must be post owner. Restores a soft-deleted post within 30 days. Returns 404 if the window has passed.

```json
{ "ok": true }
```

### `DELETE /posts/{id}/permanent`

Auth required, must be post owner. Hard-deletes the post. Only works if the post has already been soft-deleted (returns 404 otherwise).

```json
{ "ok": true }
```

### `POST /posts/{id}/vote`

Auth required.

```json
// Request
{ "direction": "up" } // or "down"

// Response 200
{ "ok": true }
```

### `DELETE /posts/{id}/vote`

Auth required. Removes the caller's vote.

```json
{ "ok": true }
```

---

## Comments

### `GET /posts/{id}/comments`

Auth required. Returns all comments on a post, oldest first.

```json
// Response 200
[
  {
    "id": "<uuid>",
    "post_id": "<uuid>",
    "user_id": "<uuid>",
    "username": "bob",
    "body": "great post",
    "created_at": "2026-05-22T10:01:00Z"
  }
]
```

### `POST /posts/{id}/comments`

Auth required. Returns 404 if the post doesn't exist.

```json
// Request
{ "body": "great post" }

// Response 200
{ "id": "<uuid>" }
```

### `DELETE /comments/{id}`

Auth required. Caller must be either the comment author or the post author. Returns 403 otherwise, 404 if comment doesn't exist.

```json
{ "ok": true }
```

---

## My profile

### `GET /me/posts?limit=&offset=`

Auth required. Returns the caller's own active posts, newest first. No proximity check — you always see your own posts. Default limit 50.

Response: same shape as `/posts/feed`.

### `GET /me/posts/deleted`

Auth required. Returns the caller's soft-deleted posts within the 30-day recovery window.

```json
// Response 200
[
  {
    "id": "<uuid>",
    "preview": "first 100 chars of body...",
    "first_image": "https://...", // null for text-only
    "created_at": "2026-05-22T09:00:00Z",
    "deleted_at": "2026-05-22T10:00:00Z"
  }
]
```

---

## Key rules

- **500m readable radius** — posts are only visible if the user is within 500m of the post's creation point. Enforced server-side on every read endpoint.
- **Author bypass** — post authors can read their own posts from anywhere (`GET /posts/{id}`).
- **Posts are immutable** — no edit endpoint. Body and location are fixed at creation.
- **Soft delete** — deleting a post hides it but keeps it recoverable for 30 days. Hard delete is permanent and requires soft-deleting first.
- **H3 for bucketing** — each post stores its H3 cell at resolutions 11, 12, 13, 14. The map and feed use these for viewport culling; actual access control is always distance-based (ST_DWithin).
- **Media** — `media_urls` is an ordered array. Posts with no images have an empty array. The first URL is the thumbnail.
- **Votes** — re-voting in the same direction is idempotent; switching direction replaces the old vote.

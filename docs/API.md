# API Reference

Interactive API documentation is also available at `/api/docs` (Swagger UI, admins only).

## Login by default

Every route under `/api/` requires an admin login unless it is on a short public list, kept in `V7CMS::Application::PUBLIC_API_ROUTES`. A route added later is protected without anyone adding a check to it. A request with no admin login gets `401`, and so does a path no route matches (so the API does not reveal which routes exist); with a login, an unknown path answers `404`. (Under Apache the generated `.htaccess` refuses some extensions, such as `.json`, `.yml` and `.rb`, before the request reaches the app, so `/api/anything.json` gets Apache's own 404 page whether or not the visitor is logged in. That returns no data and reveals nothing about which routes exist. Apache also serves a real file or directory that the site owner has placed under `api/` in the site root, and applies a custom redirect from an `/api/...` path if an admin has removed `/api` from the reserved redirect paths to create one, before the app is asked. Both are the site's own content, put there deliberately by someone with server or admin access; neither is API data.) Every response to a protected API request, whatever its status, carries `Cache-Control: no-store`, and the app never serves a file from the public folder for an `/api/` address. The public routes are:

| Method | Path | Why it is public |
|--------|------|------------------|
| `GET` | `/api/auth/me` | The public pages' admin bar and the admin app ask who is logged in; it answers `logged_in: false` itself |
| `GET` | `/api/auth/csrf` | The login forms need the token before a session exists |
| `POST` | `/api/auth/logout` | Clearing the session and the admin cookie must work when the session has already expired |
| `GET` | `/api/posts/:id/comments` | Public comments on published posts |
| `POST` | `/api/posts/:id/comments` | Visitors submit comments on published posts (reCAPTCHA and moderation apply) |

In the tables below, `Yes (admin)` means an admin login is required; the `include_drafts` rows say `Yes` for the same reason.

## Answers to a request without a login

A page whose address starts with `api` (for example `api/guide`) is served and linked at `/pages/api/guide`; a visitor without a login who opens the old `/api/guide` address (`GET` or `HEAD`, a published page, no API route at that path) gets a `301` to `/pages/api/guide` instead of the `401` below.

The `401` is JSON (`{"error":"Unauthorized"}`) unless the request asks for HTML and not JSON: a `GET` or `HEAD` whose `Accept` header lists `text/html` and does not list `application/json` (what a browser sends when someone types an API address) gets an HTML page saying sign in is required, with a link to `/admin/`. A missing `Accept` header, `*/*` (what `curl` and `fetch` send), or anything naming `application/json` gets JSON, and so does every other method. No `WWW-Authenticate` header is sent, so a browser shows no password prompt. Under Apache, when the generated `.htaccess` names the site's own `error/401.*` page, the HTML answer is handed back to Apache, which serves the site's page with status `401` (see [DEPLOYMENT.md](DEPLOYMENT.md)).

## System

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/health` | No | Health check with database status |
| `GET` | `/api/version` | Yes (admin) | Current v7cms version |
| `GET` | `/api/docs` | Yes (admin) | Swagger UI documentation |
| `GET` | `/api/spec` | Yes (admin) | OpenAPI spec (JSON); `/api-spec.json` is an alias that Apache deployments block |

## Authentication

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/auth/csrf` | No | Authenticity token for the login forms |
| `POST` | `/auth/google_oauth2` | No (requires `authenticity_token`) | Initiate Google OAuth flow |
| `POST` | `/auth/github` | No (requires `authenticity_token`) | Initiate GitHub OAuth flow |
| `GET` | `/auth/:provider/callback` | No | OAuth callback handler |
| `GET` | `/auth/failure` | No | OAuth failure handler |
| `GET` | `/api/auth/me` | No | Current user info (returns `logged_in: false` if unauthenticated) |
| `POST` | `/api/auth/logout` | No | Logout and clear session (works without a session, so an expired one can still clear the admin cookie) |

## Posts

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/posts` | Yes (admin) | List published posts (paginated) |
| `GET` | `/api/posts?include_drafts=true` | Yes | List all posts including drafts |
| `GET` | `/api/posts/:id` | Yes (admin) | Get post by ID or slug |
| `POST` | `/api/posts` | Yes | Create post |
| `PUT` | `/api/posts/:id` | Yes | Update post |
| `DELETE` | `/api/posts/:id` | Yes | Delete post |
| `PUT` | `/api/posts/:id/status` | Yes | Update post status (draft/ready) |
| `POST` | `/api/posts/:id/publish` | Yes | Publish a post (creates published version) |
| `POST` | `/api/posts/:id/unpublish` | Yes | Unpublish a post |

## Pages

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/pages` | Yes (admin) | List published pages (paginated) |
| `GET` | `/api/pages?include_drafts=true` | Yes | List all pages including drafts |
| `GET` | `/api/pages?nested=true` | Yes (admin) | List pages in hierarchical structure |
| `GET` | `/api/pages/types` | Yes (admin) | List available page types |
| `GET` | `/api/pages/:id` | Yes (admin) | Get page by ID or slug |
| `POST` | `/api/pages` | Yes | Create page |
| `PUT` | `/api/pages/:id` | Yes | Update page |
| `DELETE` | `/api/pages/:id` | Yes | Delete page |
| `PUT` | `/api/pages/:id/status` | Yes | Update page status |
| `POST` | `/api/pages/:id/publish` | Yes | Publish a page |
| `POST` | `/api/pages/:id/unpublish` | Yes | Unpublish a page |

## Comments

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/posts/:id/comments` | No | List approved comments for a published post (404 otherwise) |
| `POST` | `/api/posts/:id/comments` | No | Submit comment to a published post (requires reCAPTCHA) |
| `GET` | `/api/comments` | Yes | List all comments with filters (`?status=pending\|approved\|spam`) |
| `GET` | `/api/comments/pending_count` | Yes (admin) | Count of pending comments |
| `PUT` | `/api/comments/:id/approve` | Yes | Approve comment |
| `PUT` | `/api/comments/:id/spam` | Yes | Mark comment as spam |
| `DELETE` | `/api/comments/:id` | Yes | Delete comment |

## Users

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/users` | Yes | List all users |
| `PUT` | `/api/users/:id` | Yes | Update user admin status |

## Settings

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/settings` | Yes (admin) | Get current settings |
| `PUT` | `/api/settings` | Yes | Update settings |
| `POST` | `/api/settings/reset` | Yes | Reset to defaults |
| `GET` | `/api/settings/layouts` | Yes (admin) | List available homepage layouts |
| `GET` | `/api/settings/post-layouts` | Yes (admin) | List available post layouts |

## Theme

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/theme` | Yes (admin) | Get current theme settings |
| `PUT` | `/api/theme` | Yes | Update theme (regenerates CSS) |
| `POST` | `/api/theme/reset` | Yes | Reset theme to defaults |
| `GET` | `/api/theme/preview` | Yes (admin) | Preview theme with query params |

## Tags

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/tags` | Yes (admin) | List all tags with post counts |
| `POST` | `/api/tags` | Yes | Create tag |
| `PUT` | `/api/tags/:id` | Yes | Rename tag |
| `DELETE` | `/api/tags/:id` | Yes | Delete tag (fails if posts attached) |

## Redirects

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/redirects` | Yes | List all redirects |
| `POST` | `/api/redirects` | Yes | Create redirect |
| `PUT` | `/api/redirects/:id` | Yes | Update redirect |
| `DELETE` | `/api/redirects/:id` | Yes | Delete redirect |

## Menus

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/menus` | Yes | List all menus |
| `GET` | `/api/menus/:id` | Yes | Get menu by ID or slug with nested items |
| `POST` | `/api/menus` | Yes | Create menu |
| `PUT` | `/api/menus/:id` | Yes | Update menu |
| `DELETE` | `/api/menus/:id` | Yes | Delete menu |
| `POST` | `/api/menus/:id/items` | Yes | Add item to menu |
| `PUT` | `/api/menu-items/:id` | Yes | Update menu item |
| `DELETE` | `/api/menu-items/:id` | Yes | Delete menu item |
| `PUT` | `/api/menus/:id/reorder` | Yes | Reorder menu items |

## Assets / Uploads

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/assets/capabilities` | Yes (admin) | Check image processing support and max upload size |
| `GET` | `/api/assets` | Yes (admin) | List assets (paginated, filterable by type/search) |
| `GET` | `/api/assets/:id` | Yes (admin) | Get single asset |
| `POST` | `/api/assets` | Yes | Upload new asset (multipart form); JPEG/PNG/WebP uploads also get sized copies, listed in the response as `variants` |
| `PUT` | `/api/assets/:id` | Yes | Update asset metadata: `alt_text`, and the square thumbnail's focal point `focal_x` / `focal_y` (fractions 0.0 to 1.0 of the displayed width and height from the top-left; send both, or both `null` to go back to the centre). A bad value answers 422 and changes nothing. Changing the point remakes only the `sq320` copy. The asset JSON includes `focal_x`, `focal_y` and `updated_at` |
| `DELETE` | `/api/assets/:id` | Yes | Delete asset and file |
| `GET` | `/upload/*` | No | Serve an uploaded file or sized copy (`/upload/_sized/<size>/<key>`); query parameters are ignored |

## Content Versions

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/posts/:id/versions` | Yes | List versions for a post (`?all=true` includes auto-versions) |
| `GET` | `/api/posts/:id/versions/:num` | Yes | Get specific post version with content |
| `POST` | `/api/posts/:id/versions/:num/restore` | Yes | Restore post to version |
| `POST` | `/api/posts/:id/versions/:num/keep` | Yes | Mark version as permanent |
| `GET` | `/api/pages/:id/versions` | Yes | List versions for a page |
| `GET` | `/api/pages/:id/versions/:num` | Yes | Get specific page version with content |
| `POST` | `/api/pages/:id/versions/:num/restore` | Yes | Restore page to version |
| `POST` | `/api/pages/:id/versions/:num/keep` | Yes | Mark version as permanent |

## Forms

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/forms` | Yes | List all forms |
| `GET` | `/api/forms/:id` | Yes | Get form with fields |
| `POST` | `/api/forms` | Yes | Create form |
| `PUT` | `/api/forms/:id` | Yes | Update form |
| `DELETE` | `/api/forms/:id` | Yes | Delete form |
| `POST` | `/api/forms/:id/fields` | Yes | Add field to form |
| `PUT` | `/api/form-fields/:id` | Yes | Update form field |
| `DELETE` | `/api/form-fields/:id` | Yes | Delete form field |
| `PUT` | `/api/forms/:id/reorder-fields` | Yes | Reorder form fields |

## Form Submissions

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/api/forms/:id/submissions` | Yes | List submissions (filterable: `?filter=spam\|not_spam`) |
| `GET` | `/api/forms/:id/submissions/export` | Yes | Export submissions as CSV |
| `GET` | `/api/forms/:id/submissions/:submission_id` | Yes | Get single submission |
| `DELETE` | `/api/forms/:id/submissions/:submission_id` | Yes | Delete submission |
| `GET` | `/forms/:slug` | No | Display public form page |
| `POST` | `/forms/:slug/submit` | No | Submit form data (reCAPTCHA optional per form config) |

## Feeds

| Method | Path | Auth | Description |
|--------|------|------|-------------|
| `GET` | `/feed/rss` | No | RSS 2.0 feed |
| `GET` | `/feed/atom` | No | Atom feed |
| `GET` | `/sitemap.xml` | No | Sitemap (only when the Site URL setting is set) |

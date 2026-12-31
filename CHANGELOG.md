# Changelog

All notable changes to v7cms will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.5.1] - 2026-12-30

### Added
- **A video button in the post and page editors.** Paste a YouTube or Vimeo link and the editor inserts the player (a link to a watch page is turned into the player's address). Until now the only thing to try was pasting the player's `<iframe>` code, which the editor stores as visible text, so the page showed the code and no video. A post or page whose only content is a video or a picture can now be saved (the editors used to answer "Content is required" because such content has no text). On the public page a player from the button fills its column at 16:9 in every layout, and every `<iframe>` in a post or page gets `loading="lazy"` when the page is rendered (unless it already has a `loading` attribute), so a player is not fetched until the reader scrolls near it. A post that already shows pasted code has to be edited once: delete the code and insert the video with the button

## [0.5.0] - 2026-12-30

### Changed
- **The gem now requires Sinatra 4.2 and Rack 3.** The gemspec asked for `sinatra ~> 3.0` and `rack-protection ~> 3.0`, so a site that installed the gem ran Sinatra 3.2 on Rack 2.2 while the gem's own tests ran on Sinatra 4.2. Both pins are now `~> 4.2` with a floor of 4.2.2 (the rack-protection fixes are in 4.2.2), which takes a site past CVE-2024-21510 and CVE-2025-61921 in Sinatra and GHSA-vvhm-j6m8-64cw and GHSA-pf75-2v58-7mxg in rack-protection. `rackup` is a new runtime dependency, because Rack 3 no longer ships the `rackup` command a site uses to start a local server. Nothing in the app's behaviour is meant to change
- **Upgrading a site:** change the pin in the site's `Gemfile` to `~> 0.5.0`, run `bundle update v7cms` and restart. Under FastCGI the entry script must be the one that uses `V7CMS::FastCGI` (marked `v7cms-entry-script: 2`, made by 0.4.11 or later): Rack 3 has no FastCGI handler of its own, and an older script stops at start-up. Sign-in sessions may not carry over, so expect to sign in again. To go back, restore the previous `Gemfile` and `Gemfile.lock` and restart; the entry script works with both

## [0.4.16] - 2026-12-29

### Added
- **An offline switch.** `bundle exec rake v7cms:offline` creates `offline.flag` in the project root, and while that file exists Apache answers every request with `503` and the site's offline page; `bundle exec rake v7cms:online` removes the file. Apache does this by itself from the generated `.htaccess`, so the switch works when the app does not, and flipping it needs no restart and no new `.htaccess`. Only `error/` stays reachable while offline, so the page and its images load. The page is the site's `error/503.html`, `.shtml` or `.php` if it has one, otherwise `error/offline.html`; without either Apache answers with its own plain 503. The 503 carries `Retry-After: 3600`. Regenerate `.htaccess` once (`bundle exec rake v7cms:htaccess`) to get the rule; `v7cms:offline` says so when it is missing. The two tasks load nothing of the app, and the switch is only a file: when Ruby or the bundle itself is broken, `touch offline.flag` and `rm offline.flag` in the project root do the same. The switch is Apache's: under another server the flag file changes nothing

## [0.4.15] - 2026-12-29

### Changed
- **A request the app fails on is handed back to the site's own 500 page.** Under Apache, when the site has its own `error/500.*` named in the generated `.htaccess`, a 500 from the app is handed back through a fifth reserved path, `/__v7cms_server_error__` (answered `500` by a rewrite rule), and Apache serves the site's page with its server-side includes expanded, as it already did for a 500 of its own. API requests keep their own answer, and so does the static builder. Regenerate `.htaccess` (`bundle exec rake v7cms:htaccess`) to get the rule. `/__v7cms_server_error__` cannot be used as a redirect source, and the request log records the hand-back as status 500 with `handed-back`

### Fixed
- When the app cannot hand a 500 back (another server, or a `.htaccess` without the rule), it no longer sends the site's `error/500.shtml` or `error/500.php` as it is, with the includes or the PHP source unprocessed: only a plain `error/500.html` is sent that way, and otherwise the answer is the text `Internal Server Error`, now sent as `text/plain`

## [0.4.14] - 2026-12-29

### Added
- **A site's own 400 page.** `error/400.html`, `.shtml` or `.php` is now picked up like the 401, 403, 404 and 500 pages: the generated `.htaccess` gets an `ErrorDocument 400` line for it, so Apache serves it for the 400s Apache answers itself. The app's own 400 for a path that is not valid UTF-8 (`/pages/%c0%af`) is handed back to Apache through a fourth reserved path, `/__v7cms_bad_request__`, when a browser asked (a `GET` or `HEAD` whose `Accept` lists `text/html` and not `application/json`) and the page is wired; everything else, and every site without the page, keeps the plain text `Bad Request`. The API's JSON 400s are unchanged. Either answer carries `Cache-Control: no-store`, and `Vary: Accept` on a `GET` or `HEAD`. Regenerate `.htaccess` (`bundle exec rake v7cms:htaccess`) after adding the file. `/__v7cms_bad_request__` cannot be used as a redirect source, and the request log records the hand-back as status 400 with `handed-back`

## [0.4.13] - 2026-12-29

### Fixed
- **A login the admin list refuses now gets a page instead of a bare "Forbidden".** When the provider accepts an account that is not in `ADMIN_EMAILS` (or `ADMIN_EMAILS` is not set), the callback used to answer `403` with a JSON message. The callback is a navigation from the provider's site, and rack-protection replaces a JSON answer to such a request with the plain text `Forbidden`, so the message was never seen. The answer is now HTML with status 403. Under Apache, when the site has its own `error/403.*` page named in the generated `.htaccess`, the request is handed back through a third reserved path, `/__v7cms_forbidden__` (like the 401 and 404 hand-backs), and Apache serves the site's page; otherwise the app answers with a small built-in page that links back to the sign-in page. The page does not repeat the address that was refused, and the answer carries `Cache-Control: no-store`. Regenerate `.htaccess` (`bundle exec rake v7cms:htaccess`) to get the new rule; until then the built-in page is used. `/__v7cms_forbidden__` cannot be used as a redirect source, and the request log records the hand-back as status 403 with `handed-back`
- **A sign-in that does not complete gets a page too.** `/auth/failure` (where the login library sends a provider error, or a sign-in whose state is missing or already used, for example after going back to the provider's account chooser) answered `401` with JSON, which was replaced by the same bare "Forbidden". It now answers `401` with HTML: the site's own `error/401.*` page through the 401 hand-back under Apache, or the built-in page that links to the sign-in page. The `message` from the address is no longer repeated in the answer

## [0.4.12] - 2026-12-27

### Changed
- **Every route under `/api/` now requires an admin login unless it is on a short public list** (`V7CMS::Application::PUBLIC_API_ROUTES`, one entry per route with the reason it is public). A `before` filter decides, so a route added later is protected without anyone adding `require_login` to it. The public routes are `GET /api/auth/me`, `GET /api/auth/csrf`, `POST /api/auth/logout`, and `GET`/`POST /api/posts/:id/comments`. **API read routes that used to answer without a login now answer `401`**: `GET /api/assets`, `/api/assets/:id`, `/api/assets/capabilities`, `/api/posts`, `/api/posts/:id`, `/api/pages`, `/api/pages/:id`, `/api/pages/types`, `/api/settings`, `/api/settings/layouts`, `/api/settings/post-layouts`, `/api/theme`, `/api/theme/preview`, `/api/tags`, `/api/comments/pending_count`, `/api/version` and `GET /api`. The public site does not use any of them (its pages are static files), and the admin app only calls them after logging in. A path under `/api/` that no route matches also answers `401` without a login (it still answers `404` JSON with one; under Apache, a path ending in an extension the generated `.htaccess` refuses, such as `.json`, gets Apache's own 404 page before the app runs, logged in or not, which returns no data). Every response to a protected API request carries `Cache-Control: no-store`, and a file in the public folder is never served for an `/api/` address. The existing `{"error":"Unauthorized"}` body is unchanged. Anything of yours that read these routes without a session (a script, a monitor) now gets `401` and needs to log in, or must stop calling those routes. What is under `/api` is decided by the router's own matcher (and by percent-decoding the path), so `/%61pi/settings` and similar spellings need a login too
- The `401` for an `/api/` request without a login is an HTML page when the request is a `GET` or `HEAD` whose `Accept` header lists `text/html` and not `application/json` (someone typing the address in a browser). Under Apache, when the site has its own `error/401.*` page named in the generated `.htaccess`, the request is handed back to Apache through a second reserved path, `/__v7cms_unauthorized__` (like the 404 hand-back), and Apache serves the site's page with status 401; otherwise the app answers with a small built-in page. A missing `Accept` header, `*/*`, `application/json` and every other method get JSON as before. No `WWW-Authenticate` header is sent. `Accept` entries with `q=0` are ignored (`text/html;q=0` does not ask for HTML). Every unauthenticated `401` carries `Cache-Control: no-store`, and the JSON one is sent as `application/json`. The hand-back is only used when the site's `.htaccess` has both the `ErrorDocument 401` line and the rewrite rule for `/__v7cms_unauthorized__` (the 404 hand-back likewise needs its own rule). The request log records a handed-back 401 as status 401 with `handed-back`. `/__v7cms_unauthorized__` cannot be used as a redirect source
- **A published page whose address starts with `api` is linked and served at `/pages/<path>`** (`/pages/api/guide`), because every path under `/api/` now needs a login and the page could no longer be reached at `/api/guide`. `V7CMS::Page#public_path` is the one place that decides a page's public address (`/pages/<path>` when the first segment is `api`, `/<path>` for every other page, so `apiary` is unchanged); menu items and the breadcrumb, subpage and back links in the page view use it. An old link to `/api/guide` from a visitor with no login is answered `301` to `/pages/api/guide` (the same with a trailing slash or a percent-encoded spelling, `GET` and `HEAD` only, no query string, `Cache-Control: no-store`), but only when the path matches no API route and the page is published; every other unknown path under `/api/` still answers `401`. A new top-level page with the slug `api` is refused (`422` through the admin API) and so is renaming or moving a page into that address; a page that already has it can still be saved while its slug and parent stay as they are, and a child of it is allowed. The static build, the sitemap and the generated `.htaccess` already used `/pages/...` or listed `api` as an app prefix, so they are unchanged
- The OpenAPI description at `/api/spec` now matches the login rule: every operation outside the public list declares the admin session requirement and a `401` response, and the five public routes declare no requirement (the old text tied authentication to drafts and left it off most reads)
- The gemspec licence is `EUPL-1.2`, matching the `LICENSE` file and the README (it said MIT by mistake). The Rack-derived FastCGI handler keeps Rack's MIT notice in `LICENSE-rack.txt`.

### Fixed
- **A request path that is not valid UTF-8 is answered `400 Bad Request` instead of raising and answering `500`.** Apache decodes percent-encoding before the app sees the path, so `/pages/%c0%af`, `/forms/%ff` and `/api/posts/%ff/comments` reached the database lookups as raw bytes. The path is checked before any route runs, as received and percent-decoded, and nothing from the request is echoed back. A path that is valid UTF-8 but arrived as untagged bytes (`/forms/caf%c3%a9`) is marked as UTF-8 and now gets its `404`.

### Security
- nokogiri is updated to 1.20.0 and the minimum raised to 1.19.8, for GHSA-6hw9-9f4r-6qjx, GHSA-gqcm-cgjr-rj43 and GHSA-m2m9-x8hc-cr69.

### Upgrading
Run `bundle exec rake v7cms:htaccess` in the site so the generated `.htaccess` has the new `/__v7cms_unauthorized__` rule (without it the 401 hand-back cannot be answered by Apache).

## [0.4.11] - 2026-12-27

### Added
- `V7CMS::FastCGI`, a FastCGI handler of v7cms's own, derived from `Rack::Handler::FastCGI` in Rack 2.2 (MIT; the licence text is in `LICENSE-rack.txt`). Rack 3 removed that handler, so the gem needs one before it can move to Sinatra 4 / Rack 3. It works on Rack 2.2 and 3.2: header values may be a String (newline-joined) or an Array, headers whose key starts with `rack.` are not sent (following rack/rackup pull requests #41 and #42), response bodies that only respond to `call` are streamed, and a non-String header value or body part no longer crashes the process. An error in the app or while writing is logged to the FastCGI error stream and answers `500` if nothing was sent yet, instead of ending the process. That holds on every path of a request (building the environment, the headers, closing the body or the input, finishing); only an interrupt, a signal, an exit or running out of memory ends the process. The whole header block is built before anything is written, header values are split on `\r\n` or `\n` with control characters removed (an empty value, or an empty item of an array, is sent as an empty value), a header is sent only when its name is an HTTP token (ASCII letters, digits and ``!#$%&'*+-.^_`|~``), and the stream a streaming body receives behaves like an IO (`write` goes to the response and `read` comes from the request body, with `read`, `read(n)` and `read(n, buffer)` as `IO#read` does them; `close_read`, `close_write` and `closed?` exist, closing the stream does not close the request body, and reading or writing after closing raises `IOError`). A failure after the response has started leaves the client a shortened body and the error in the server's error log. Form uploads were checked at 6 MB through the handler The `fcgi` gem is only required when the handler runs, and `FCGI::Stream` is no longer patched globally
- `rake v7cms:fcgi`: rewrites `index.fcgi` from the gem's template, keeping the existing first line when it is a shebang (so the server's absolute Ruby path survives), with mode 0755, replacing the file atomically. It says whether it created, updated (old and new `v7cms-entry-script` numbers) or left the file as it was. Before replacing a different file it saves the old one as `index.fcgi.bak` (the original's permissions without execute bits, so 0644 for a 0755 script and 0600 for a 0700 one, and the original's group; a name the generated `.htaccess` refuses to serve) and says so. The copy is built under a random name (mode 0600, group set before anything is written) and renamed over the old copy, so a failure leaves the previous copy as it was, and if the group cannot be set the task stops before changing anything; it refuses an `index.fcgi` that is a symbolic link, drops a byte order mark, replaces a file that is not valid UTF-8, fixes the mode of an already current file (and says so), and works on the current directory like `rake v7cms:htaccess`

### Changed
- The `index.fcgi` template runs `V7CMS::FastCGI` and carries `# v7cms-entry-script: 2`. It falls back to Rack's own handler when the installed gem has no `V7CMS::FastCGI`, and stops with a message when neither exists
- `rake v7cms:setup` still skips an existing `index.fcgi`, but prints a line saying to run `rake v7cms:fcgi` when that file is older than the template

### Upgrading
Run `bundle exec rake v7cms:fcgi` in the site, then restart the app processes (end the running `index.fcgi` processes). Nothing changes for a site that does not do this yet: its old `index.fcgi` keeps using Rack 2's handler, which still works on Rack 2.

## [0.4.10] - 2026-12-26

### Added
- A request log, so the goal of reaching Ruby as rarely as possible can be measured. Every request the app handles (including ones that end in `halt`, an error or a redirect, and a 404 handed back to Apache) appends one tab-separated line to `log/requests-YYYY-MM-DD.log` (local date): ISO 8601 local time, method, path without the query string (control characters removed, at most 200 characters), the response status, and `handed-back` when the app handed a 404 to Apache (logged as 404). It holds no IP address, user agent, referrer, query string or user id. Requests made by the static builder are not logged. It is a small Rack middleware (`V7CMS::RequestLog::Middleware`), so it sees the final status on every Sinatra and Rack version. A failure to write is swallowed and warned about once per process. Files older than 30 days (see `V7CMS_REQUEST_LOG_DAYS`) are deleted, checked once per process per day. Set `V7CMS_REQUEST_LOG=off` (or `0`, `false`) to turn it off; it is off in the test environment unless the variable is `1`. **Sites that keep their project in git should add `log/` to `.gitignore`**
- `rake v7cms:stats`: for `DATE` (default yesterday), or the `DAYS` days ending on it, prints how many requests reached Ruby, how many requests Apache logged, the share, and the ten paths that reached Ruby most often (numeric ids shown as `:id`). `ACCESS_LOG` names an Apache access log file or directory; without it the task looks in `~/logs/<host>/https/` for the Site URL's host (with and without `www.`), using `access.log.YYYY-MM-DD`, then `.gz`, then `access.log`, always filtering lines by their own date. With no access log it still prints the Ruby counts and says the total is unknown
- `rake v7cms:stats:record`: takes the same `DATE`, `DAYS` and `ACCESS_LOG` as `v7cms:stats` and saves one row per day to `log/stats-history.tsv` (`date`, `reached_ruby`, `total`, `share_percent`; tab-separated, oldest first, one decimal). A day with no request log is not recorded; `total` and `share_percent` are empty when the total is unknown or the access log looks incomplete. A date already in the file is replaced, but a row with a total is never replaced by one without. The file is written to a temporary file and renamed, and lines it cannot read are kept after the header. It holds only dates and counts, so it can be kept forever, and the request log's clean-up never touches it. Meant for a daily cron line with `DAYS=3`
- `V7CMS_REQUEST_LOG_DAYS`: how many days of request logs to keep (default 30; `0` keeps them forever; anything that is not a whole number of 0 or more falls back to 30 with one warning per process)

### Changed
- Pages load `/css/output.css?v=<gem version>` and `/css/theme.css?v=<gem version>-<theme change time>`, so an upgrade or a theme change reaches browsers although Apache caches CSS for 30 days. A theme change already rebuilds every built page, so built pages pick up the new URL

## [0.4.9] - 2026-12-25

### Added
- Sized copies of uploaded images, made at upload and by `rake v7cms:images:resize`, kept under `upload/_sized/<size>/<key>` (see the API and architecture docs)
- Public pages use the sized copies of uploaded images. A post or page image that points at `/upload/<key>` gets a `srcset` listing the width copies (`w480`, `w960`, `w1280`) on disk, but only when the original's displayed width is known (from its asset record, else from the file) and every width narrower than the original exists (a partial set would make a browser ignore `src` and stretch a small copy), `sizes="(max-width: 896px) 100vw, 896px"` (the original's own width in place of 896 when it is narrower, so a small image is not stretched to the column), and `loading="lazy"` and `decoding="async"` unless the image already sets them. An original at most 1280 wide is listed last with its own width; a wider one is not listed, and the square copy is never used. The page hero image gets the same `srcset` and `sizes` (without lazy loading) when it points at this site's own `/upload/` (the Site URL must be set) and is at most 2.8 times as wide as it is tall (the fixed-height hero box would have to enlarge a copy of anything wider, so a wider hero keeps the original), and share tags keep the original. An image with no width copy, an image with a query string or its own `srcset`, and everything else in the content are left as they were. Stored content, the API and the feeds are not changed. **After upgrading, run `rake v7cms:images:resize` once** to make copies for existing images: it can be re-run, skips what exists, and rebuilds the static site when it made copies
- Uploading removes any sized copy already at the new file's key, whatever the file is. Deleting an asset that had a width copy rebuilds the whole static site, because pages already built list those copies in their `srcset`. Remaking the square for a focal point runs one at a time per image (a lock file under `upload/_sized/.locks/`) and uses the point stored when it runs; if the square cannot be made, the old one is removed so it cannot show a crop that no longer matches (saving the point again remakes it)
- Copies keep the image's ICC colour profile (all other metadata is removed), are made with one ImageMagick thread, and are read with the decoder matching the upload's content type; one size that fails does not stop the others. A stored file's extension is reduced to lowercase letters and digits
- The admin media library shows the square 320px copy as the thumbnail when there is one
- A focal point for the square thumbnail: click the spot that matters on an image in the media library (or move the point with the arrow keys, Shift for finer steps) and the 320px square is cropped around it (nothing set means the centre). "Reset to centre" clears it. Stored as nullable `focal_x` and `focal_y` on `assets` (a new migration: run `rake v7cms:install_migrations` and `rake db:migrate`; until then a focal save answers with an error that says so), set through `PUT /api/assets/:id`; only the `sq320` copy is remade. While a save is under way, newer input is kept and sent when it ends (the latest point wins, per image), a pending arrow-key change is sent at once when another image is selected or the panel is closed, and the point is also described in text for screen readers. The admin appends `?v=<updated_at>` to thumbnail URLs so a new crop shows at once; public pages are untouched. The admin page loads its script as `/js/admin.js?v=<gem version>` so an upgrade is not run with a cached older script (a spec fails when the two differ)

### Removed
- `V7CMS::ImageTransformer` and query-string resizing on `/upload/...` (`w`, `h`, `fit`, `q`, `format`); a query string on an upload URL is now ignored and the original is served
- The `upload/.cache` directory of resized images; `rake v7cms:images:resize` deletes it

## [0.4.8] - 2026-12-24

### Changed
- Under Apache, when the site has its own `error/404.*` page, a 404 the app answers for a page (an unknown post, for example) is handed back to Apache, which serves the site's page as it does for any other missing URL, so server-side includes work for those 404s too. API 404s are unchanged, and so are 403 and 500 responses from the app and the short plain-text 404s for a missing script or upload. It applies under Apache with FastCGI or CGI; another server in front of the app gets the app's own 404 as before. No configuration; it needs the `.htaccess` from 0.4.6 or later. The path the app names for this, `/__v7cms_not_found__`, is reserved: the generated `.htaccess` answers 404 for it before any redirect or file rule, and it cannot be the source of a redirect

## [0.4.7] - 2026-12-24

### Added
- A floating admin bar. A page view by a visitor no longer calls the app: the inline `/api/auth/me` check is gone from every page. Logging in now sets a `v7cms_admin=1` cookie (a browser-session cookie, not HttpOnly, `SameSite=Lax`, `Secure` when the session cookie is). It is only a hint and grants nothing: no route reads it. After the page has loaded, a small inline script loads `/js/admin-bar.js` only in a browser that has the cookie. The script asks `/api/auth/me` once and, for a logged-in admin (a logged-in user who is not an admin sees no bar), shows a bar fixed to the top with an Admin label, a link to the admin, an "Edit this post" or "Edit this page" link and the user's name. If nobody is logged in it removes the stale cookie and shows nothing. Logging out, and `/api/auth/me` for a logged-out browser, clear the cookie, and `/api/auth/me` is sent with `Cache-Control: no-store`. The bar's height is added to the page's own top padding, and a fixed or sticky element stuck to the top of the page is moved down below it
- A built post or page carries `data-v7cms-type` and `data-v7cms-id` on `<body>` so the bar knows which record the page shows. The admin app cannot open one record from a link yet, so the edit link opens the admin
- `public/js/admin-bar.js` is linked by `rake v7cms:assets` like the other scripts. **Run `v7cms:assets` and `v7cms:build` after upgrading**

### Changed
- The "Admin" link in the header menu is replaced by the bar. The empty-home-page prompt to open the admin still appears, for a logged-in admin
- Comments load when the comments section comes within 300px of the viewport (at once when the page is opened at a link inside the section, or in a browser without `IntersectionObserver`) rather than on every page view
- Google's reCAPTCHA script is no longer part of a built page. It loads on the first focus, touch or click in a comment or embedded form, or at submit, and only once for a page with both. The load gives up after 10 seconds and the visitor sees the "spam protection is still loading" message with what they typed kept; the next try loads the script afresh. An embedded form's button is now disabled as soon as it is submitted, so a click while the script downloads cannot post twice. The site key and flag stay in the page. The script URL is built with `encodeURIComponent`, which can encode a rare key character differently from before

## [0.4.6] - 2026-12-24

### Changed
- An error page the site keeps in `error/` (`401`, `403`, `404` or `500`, as `.html`, `.shtml` or `.php`) is now served by Apache itself: the generated `.htaccess` gets an `ErrorDocument` line for each one found. The file is never modified, and for an error Apache answers it is served exactly as it is, so server-side includes in it work. Before, only the app used these files, read as plain text, so includes were sent as dead comments, and a 401 or 403 answered by Apache used the server default. A site with no `error/404.*` keeps the pre-built not-found page. **Needs the `.htaccess` regenerated**; regenerate it again after adding or removing an error page
- A missing URL under an app prefix (`/posts/nope`) is still answered by the app, which sends the same file as plain text


## [0.4.5] - 2026-12-23

### Added
- A pre-built 404 page, `public/404.built`, rendered from the same page the app shows for a missing URL (the route `/404.html` answers 404 to a visitor and 200 to the builder). It is rebuilt with every site-wide change. It is not called `404.html`, so a `public/404.html` the site keeps is never overwritten or pruned. Apache shows it, without starting the app, for any URL outside the app's own prefixes that is not a file, a built page or a redirect. A missing URL under an app prefix (`/posts/nope`, `/api/nope`) still gets the app's own 404

### Changed
- Apache starts the app only for the app's own prefixes (`/api`, `/auth`, `/forms`, `/upload`, `/health`, `/feed`, `/posts`, `/pages`) and `/api-docs.html`. Any other path that is not a real file, directory or built page is answered 404 by Apache with the pre-built page, so bots asking for `/wp-login.php` and similar no longer start Ruby. The list of prefixes lives in one place, `HtaccessGenerator::APP_PREFIXES`, and a spec fails if the app gains a route that Apache would not send to it. **Needs the `.htaccess` regenerated**
- **Behaviour change:** the short-slug fallback is removed. A child page was reachable at `/child` and `/pages/child` as well as `/parent/child` whenever its slug was unique; now it is reachable only at its full path, and `/child` is a 404. An old `/pages/child` link to a child page now redirects (301) to `/pages/parent/child` when exactly one published page has that slug. Bare `/child` needs an explicit redirect from `/child` to `/parent/child`
- A file the site keeps at the top of `public/` (a favicon, an images folder) is served by Apache from there. The app used to serve these; with the new routing it no longer sees the request
- A page's vanity URL (`/about`) is a 404 under Apache until the page has been built; `/pages/about` is still served by the app in that case

### Fixed
- Text and JSON files in the root `/.well-known/` (`security.txt`, `mta-sts.txt`, `assetlinks.json` and the like) are served. The rules that block `.txt` and `.json` files refused them, although the directory itself was already exempt
- `robots.txt` and `.well-known/` kept in `public/` are served again: the rule that serves files from `public/` rewrites to `/public/...`, where the text-file and dotfile blocks rejected them. Both exemptions now cover the `public/` targets; other dotfiles and text files there stay blocked
- A redirect can no longer be saved for `/public` or anything under it, and the generated `.htaccess` lets Apache fetch the not-found page before any redirect rule applies, so a stored redirect cannot capture the error document
- The generated `.htaccess` blocks the site's `views/` directory and `.erb` files. A site with its own templates in the document root had their source readable over HTTP
- A redirect for `/sitemap.xml` that was moved and saved again in the same transaction no longer leaves the sitemap unbuilt: every short path the redirect had is remembered until the change is reported
- A redirect stored as `/sitemap.xml/` (a row saved before trailing slashes were normalized) is now recognised when it is deleted or moved, so the sitemap is built again

### Upgrading
Regenerate `.htaccess` and run `rake v7cms:build`. Until the build has run Apache answers unknown URLs with its own plain 404. A site that keeps `public/` in git should ignore `public/404.built` (the generated `.gitignore` now lists it). Add redirects for any child-page short URLs you still want.

## [0.4.4] - 2026-12-23

### Added
- A Site URL setting (`https://example.com`, no path) in the admin settings. When it is set, the feeds and the sitemap are built ahead of time and the page head gets canonical, Open Graph and Twitter tags. Leave it blank and the feeds stay dynamic (they now show published content), with no sitemap and no canonical or share tags
- A sitemap at `/sitemap.xml` listing the home page, published posts and published pages (with the `/pages/` URL); a post whose slug has a `/` or is `.` or `..` cannot be reached by URL and is left out. It is served only when the Site URL is set
- Canonical, Open Graph and Twitter tags in the head of the home page, posts and pages, only when the Site URL is set. A page's canonical URL is always its `/pages/...` URL, including when it is visited at its vanity URL. A page's published hero image is the share image. The 404 page, the form page and admin pages have none

### Changed
- `/feed/rss`, `/feed/atom` and `/sitemap.xml` are built as files (`public/feed/rss.built`, `public/feed/atom.built`, `public/sitemap.built`) once the Site URL is set, and Apache serves them without starting the app. They rebuild when a post is published, edited or removed, and `rake v7cms:build` prunes them. Without a Site URL the app still answers these URLs, and a build writes no feed or sitemap file and removes any left from before it was cleared. The feed link in the page head is unchanged. **Needs the `.htaccess` regenerated**
- The feeds use each post's published title and content and its published time, so a saved draft edit does not appear in the feed until it is published. Links in the feeds use the Site URL when it is set, instead of the request's host
- A post slug with a space, `&` or a non-ASCII letter is percent-encoded the same way in the feeds, the sitemap and the canonical tag
- The feeds' own timestamp (RSS `lastBuildDate`, Atom `updated`) now also advances when a post is unpublished, deleted or renamed while published, and when the settings change; it never moves backwards. A new `feeds_changed_at` setting column holds the stamp (run `rake db:migrate`)
- The sitemap has no `<lastmod>`. A post or page can change without a new content version (an embedded form changes, a subpage list changes), so a date taken from the published version could be wrong, and the element is optional
- A migration records the live hero image on each page version published before the image was recorded, so a draft hero edit no longer shows publicly on those pages

### Upgrading
Run `rake v7cms:install_migrations` and `rake db:migrate`, regenerate `.htaccess`, set the Site URL in the admin settings, then run `rake v7cms:build`. The generated `.gitignore` now lists `public/feed/` and `public/sitemap.built`; add them to an existing one.

## [0.4.3] - 2026-12-20

### Changed
- A published page is served at its vanity URL (`/about` for `/pages/about`) from its built file, so Apache answers without starting the app. The app's own prefixes, real files and custom redirects keep priority, and the short-slug fallback (`/child` for `parent/child`) is still dynamic. **Needs the `.htaccess` regenerated**; until then vanity URLs are served dynamically as before
- A page's hero image now waits for publish like its title and content: the page and the lists show the image recorded on the published version, and changing only the hero image marks a published page as having unpublished changes and sets it back to draft. The admin editor and API still show the draft image

### Fixed
- Changing a published page's hero image no longer shows on the live site before it is published

## [0.4.2] - 2026-12-15

### Added
- The home page and the pages that use a layout template (`blog_list`, `blog_grid`, `hero_grid`, `magazine`, `minimal`, `portfolio`, `landing`) are pre-built as files (`public/index.html`, `public/pages/<path>/index.html`) like posts and standard pages, so Apache serves them without starting the app. They rebuild when a post, tag, page, setting, theme, menu or form changes; a comment rebuilds only its post. `rake v7cms:build` prunes `public/index.html` and these files like the others. Nothing else at the top level of `public/` is ever written or deleted

### Changed
- The generated `.htaccess` has a new rewrite rule before the FastCGI root rule: `/` is served from `public/index.html` when the file exists and the request has no query string, so the admin's theme preview (`/?theme_preview=1&...`) still goes to the app. **Upgrading needs the `.htaccess` regenerated and `rake v7cms:build` run**; until then the home page is served dynamically as before
- The theme preview in the admin (`/api/theme/preview`) lists the published title and content of posts, like the public home page
- Built HTML (the home page, list pages, posts, pages and the admin page) is now sent with `Cache-Control: no-cache` instead of `max-age=3600`, so a publish is visible on the next load; the browser revalidates and Apache answers 304 when nothing changed. **Needs the `.htaccess` regenerated**

### Fixed
- The home page and list pages show only published content: a saved draft edit of a published post or child page no longer appears in the lists until it is published. The title and intro of a list page also come from its published version
- Links to child pages in a list use the page's full path (/pages/parent/child) instead of just its last segment

## [0.4.1] - 2026-12-13

### Fixed
- The comment count and "Load More" on posts: the script read the total from the wrong place in the API response, so the count never showed and only the first 20 comments could be seen
- The comment form on a site with no reCAPTCHA key: the Google script is no longer loaded and the form submits without a token. Embedded forms treat a blank key the same way
- Titles, descriptions, keywords, the author name and the feed link titles containing quotes or angle brackets broke the page head; they are now escaped, as are a page's hero image URL and alt text
- The meta description of a post or page is now built from the decoded text of the content: named entities such as `&nbsp;`, `&hellip;` and `&rsquo;` print as characters instead of literal text, content that is only a non-breaking space falls back to the site's meta description, and the cut at 151 characters can no longer split an entity. A post or page with no text of its own (for example only an image) uses the site's meta description
- Titles, the site name and the tagline were printed unescaped in the page body (post and page headings, breadcrumbs, subpage and back links, the header), so a title such as `A <b> B` could change the page around it; they are now escaped. Menu labels were already escaped. The same fix covers the home page and the layout-template pages (`blog_list`, `blog_grid`, `hero_grid`, `minimal`, `portfolio` and `landing`): post and page titles, the welcome title and subtitle, hero image URLs and slugs in links, and the name and description on the standalone form page. The excerpts there are covered by the next entry
- The `magazine` homepage layout returned an error whenever there was a post to show, because it called a helper that does not exist. It now prints its excerpts as plain text
- The public comments list (`GET /api/posts/:id/comments`) answered for draft and unpublished posts; it now returns 404 unless the post is published. Submitting a comment (`POST /api/posts/:id/comments`) to a post that is not published now also returns 404 and creates nothing; before, it was accepted
- The comment form threw a generic error when reCAPTCHA had not finished loading. Comment and embedded form submits now ask for a token from reCAPTCHA (the Enterprise object when Enterprise is configured) when a site key is set. If its `execute` is not available yet, or fails, nothing is sent: the visitor sees "Spam protection is still loading. Please try again in a moment." and the form stays filled in. With no site key the submit goes without a token
- Plain text printed into pages is now escaped: the footer text, dates (the date format is free text), page paths in links, and the excerpts on the home page and layout-template pages (`blog_list`, `blog_grid`, `hero_grid`, `minimal`, `portfolio`, `landing`), which are now decoded plain text cut to the same length as before. A footer text that contained HTML now shows it as text
- A comment author's address was checked with a pattern that was not anchored, so a value such as `javascript:alert(1)//http://x` was accepted and could end up in a link. Only a whole `http://` or `https://` address is accepted now, the public and admin comment lists return no address for a stored value that fails the check, the comment list script links an author only for such addresses and escapes quotes in what it prints, and the admin comment list links the address only when it starts with `http://` or `https://`
- The embedded form's slug, field names, field types and number and length limits are escaped where they are printed into attributes

### Changed
- The comment and form scripts are requested as `/js/comments.js?v=<version>` and `/js/forms.js?v=<version>`, so a browser fetches the new copy after an upgrade
- Posts with comments make one fewer request to the app on load: whether comments are open is decided when the page is built, and the post template now shares the comments block used by the layouts
- Commenting that is closed on a post or site-wide no longer hides the comments already approved. The built page keeps the heading with its count and the list, and shows "Comments are closed for this post." where the form was, with no form, no reCAPTCHA script and no site key. A post with comments closed and none approved shows no comments block. A post's page is rebuilt when one of its comments becomes publicly listed (approved and not spam) or stops being listed, when a listed comment is created or deleted, and, for both posts, when a listed comment is moved to another post. A new unapproved comment, and marking as spam or deleting a pending comment, rebuild nothing
- Whether the form or the closed notice shows is decided when the page is built: a page served from cache, or built before comments were closed, still shows the form until a submit is refused, and then the form is replaced by the same closed notice

### Notes
- After upgrading the gem run `bundle exec rake v7cms:assets` and then `bundle exec rake v7cms:build`. `v7cms:assets` relinks the gem's files in `public/js` and `public/css` that are links, and replaces `public/admin` wholesale (anything you added there is deleted). It skips any regular file already in `public/js` or `public/css`, including copies made by an earlier run that could not create links, so those stay at the old version and the comment fixes in this release do not reach visitors. To refresh them, check `ls -l public/js public/css`, delete the regular files named `admin.js`, `comments.js`, `forms.js`, `input.css` or `output.css` that you did not edit on purpose, and run the task again; files of your own are never touched. See docs/DEPLOYMENT.md
- The reCAPTCHA site key is written into built files, so after changing `RECAPTCHA_SITE_KEY` (or the enterprise variables) run `bundle exec rake v7cms:build`. A deploy already does this
- If `RECAPTCHA_SECRET_KEY` (or both `RECAPTCHA_PROJECT_ID` and `RECAPTCHA_API_KEY`) is set but `RECAPTCHA_SITE_KEY` is blank, the browser sends no token. The server scores a missing token as 0.0, so comments are rejected and embedded form submissions are rejected or marked as spam, depending on the form's setting. Set the site key together with the secret, or neither
- Visitors with no session cookie can still post comments and submit embedded forms. A spec pins this by running `Rack::Protection` with the production options in front of the application, on the repository's bundle; cross-origin submissions are rejected by that middleware

---

## [0.4.0] - 2026-12-11

### Changed
- Static files are now built by rendering each public path through the application (`V7CMS::StaticSite`), so a built page is byte-for-byte what the route returns. `V7CMS::PostRenderer`, `V7CMS::PageRenderer` and `V7CMS::StaticHtmlHelper` are removed
- `rake v7cms:build` rebuilds everything and prunes: it deletes any `index.html` under `public/posts` and `public/pages` that does not belong to a published post or standard page, including files placed there by hand. `v7cms:regenerate` runs the same build but reports failures without failing (see the upgrade steps). The broken `posts:*` rake tasks are removed
- Rebuilds triggered during an admin request run once at the end of the request
- Static builds are serialised across processes with a lock file at `public/.static-build.lock`, so concurrent builds cannot bring back a page that was just unpublished

### Fixed
- `/pages/...` and vanity page URLs showed edits made after publishing; they now show the published version
- `[form:slug]` shortcodes were only expanded in static files, not by the routes
- Static files went stale after: any Setting change (site title, tagline, footer, date format, meta tags), a post slug change (the old URL kept serving), publishing or removing a child page (parent subpage list), and editing a form embedded in a post or page
- Published posts had no comments section, because the static template never included it
- The copyright year was frozen at build time
- Post slugs that could not be served statically (containing dots or other characters outside the `.htaccess` rewrite pattern) are no longer written to disk; those posts are served dynamically

**Upgrade steps:** this is a minor-version bump, so a Gemfile pinned to `~> 0.3.0` will not pick it up. Change the constraint to `~> 0.4.0`, run `bundle update v7cms`, then run `bundle exec rake v7cms:build`.

`v7cms:build` exits non-zero if any path fails to build, and any error raised by the build propagates. `v7cms:regenerate` runs the same build and prints the same output, but never fails the deploy: it only warns about failed paths or a raised error (with the error class and message) and exits 0, so existing deploy chains (`db:migrate && v7cms:regenerate && restart`) keep going. Both tasks now load `.env` before building.

---

## [0.3.15] - 2026-12-10

### Security
- Generated `.htaccess` now drops the client-supplied `X-Forwarded-Host` request header (`RequestHeader unset X-Forwarded-Host`). This is a mitigation for CVE-2024-21510 (GHSA-hxx2-7vcw-mqr3) while the gem still runs on Sinatra 3: Sinatra before 4.1.0 trusts that header when it builds redirect URLs, so a forged value sent a redirect such as `/api/docs` to an arbitrary host. Sites behind a reverse proxy that sets the header itself need to remove the line
- **Upgrade step:** existing Apache installs must regenerate `.htaccess` after updating the gem (`bundle exec rake v7cms:htaccess`). Updating the gem and restarting FastCGI alone leaves the deployed file unchanged and the site still exposed

---

## [0.3.14] - 2026-12-04

### Security
- Raised dependency floors so installs pick up fixed releases: `image_processing` `~> 2.0, >= 2.0.3` (code and command execution through operation and option names), `oauth2` `~> 2.1` (credentials leaking across cross-origin redirects; now a direct dependency because the resolver otherwise keeps 2.0.x), `omniauth` `~> 2.2` (host header injection), `nokogiri` `>= 1.19.5` and `sqlite3` `>= 2.10.2`
- Development lockfile updated for the advisories reported by `bundle-audit`: rack 3.2.9, rack-protection and sinatra 4.2.2, puma 8.1.4, activesupport 8.1.4.1 and addressable 2.10.0

### Changed
- `image_processing` moves from 1.x to 2.x. `V7CMS::ImageTransformer` uses the same pipeline calls and needs no changes; ImageMagick is still reached through `mini_magick`
- Development Ruby is 3.4.13 (3.4.0 through 3.4.12 are affected by the November 2026 Regexp and String case conversion advisories)

### Removed
- Leftover static feed generation. Saving a Post or Setting no longer writes `public/feed.xml` and `public/atom.xml`, and the `feeds:regenerate` rake task is gone. Feeds are served dynamically at `/feed/rss` and `/feed/atom`

---

## [0.3.13] - 2026-09-15

### Fixed
- Generated `.htaccess` no longer blocks `robots.txt` (the text-file rules returned 404 for it, so crawlers ignored the site's disallow list) or `.well-known/` (ACME challenges and other RFC 8615 files). All other dotfiles and text files stay blocked

---

## [0.3.12] - 2026-09-15

### Fixed
- The admin API docs page loads its OpenAPI spec from `/api/spec` instead of `/api-spec.json`. The generated `.htaccess` returns 404 for every `*.json` path before the app runs, so on Apache deployments the docs page could never load the spec. `/api-spec.json` remains as an alias for Rack/Puma deployments

---

## [0.3.11] - 2026-09-15

### Changed
- **OAuth logins start with a POST** (#100): `allowed_request_methods` is POST only, so a link prefetcher cannot hit the request phase and regenerate the OAuth state. The admin login buttons fetch the session's authenticity token from the new `GET /api/auth/csrf` (marked `no-store`) and submit a form; OmniAuth's default request validation checks it. OpenAPI definitions updated
- **API docs are admin-only** (#98): `/api-docs.html` and `/api-spec.json` require a logged-in admin. The docs page moved out of the gem's static directory, and `rake v7cms:assets` no longer symlinks it into the project's `public/` (an existing symlink is removed on the next run)
- **Static HTML follows the theme's header and footer styles** (#99): pre-rendered posts and pages now use the same `ThemeStyleHelper` as the dynamic layout for default/minimal/prominent headers and default/minimal/centered footers, so a theme change regenerates matching files

### Removed
- Stale `app/views/` duplicate of `lib/v7cms/views/` and the unused Tailwind v3 `tailwind.config.js` (#97); the layout fallback now points at the gem views

### Fixed
- `db/development.sqlite3` and `db/test.sqlite3` are no longer tracked in the repository (#97)

### Upgrade notes
- After deploying, test a real Google and GitHub sign-in: the login flow changed from GET links to POST forms

---

## [0.3.10] - 2026-09-13

### Security
- Google OAuth now enforces the OAuth `state` parameter on callback (login CSRF protection), matching the GitHub provider. The `provider_ignores_state` bypass dated from November 2025 session-cookie problems that no longer apply. The state flow for both providers is covered by specs that run the real strategies

---

## [0.3.9] - 2026-09-13

### Fixed
- Deleting a page's static HTML (unpublish, destroy, or layout-page cleanup) now removes only that page's `index.html` and prunes empty directories; previously the whole slug directory went, taking child pages' static files with it
- Database redirect lookup is symmetric for trailing slashes: rows saved as `/foo/` now also match a request for `/foo`
- Redirect `short_path` is normalized without a trailing slash, so `/foo/` is rejected as a duplicate of `/foo`; the `.htaccess` generator emits one rule for legacy rows that exist in both forms
- Generated `.htaccess` no longer duplicates `X-Content-Type-Options` and `X-Frame-Options` on FastCGI responses (the app's headers land in Apache's `always` table, so they are unset in both tables before being set once)
- `rake v7cms:tailwind` cleans up its temporary directory even if writing the entry file fails; the integration spec now also covers project `public/**/*.html` and `public/**/*.js` sources

---

## [0.3.8] - 2026-09-13

### Fixed
- **`rake v7cms:tailwind` built an empty-ish stylesheet when `vendor/bundle` was gitignored**: the Tailwind v4 CLI has no `--content` flag (it was silently ignored) and auto-detects sources from the working directory while honouring `.gitignore`, so the gem's views were only picked up by accident. `input.css` now registers the gem's views/public with explicit `@source` directives and disables auto-detection; the rake task adds the consuming project's `views/` and `public/` through a generated entry file

---

## [0.3.7] - 2026-09-13

### Fixed
- Removing the stale static file of a layout-template page now deletes only that page's `index.html` and prunes empty directories, instead of removing the whole slug directory (which also held the static files of child pages)

---

## [0.3.6] - 2026-09-13

### Fixed
- **Layout-template pages went stale**: pages using a layout template (`blog_list`, `blog_grid`, `portfolio`, ...) were pre-rendered with the plain "standard page" template and then served by Apache ahead of the app, so a blog index page never showed its posts. These pages are no longer pre-rendered; any existing static copy is removed on the next publish or `rake v7cms:regenerate`, and Apache falls through to the dynamic route
- **Trailing slashes**: `/blog/` now behaves like `/blog` for database redirects, `/pages/*`, and vanity page URLs. Generated `.htaccess` redirect rules accept an optional trailing slash
- **Static HTML parity**: pre-rendered posts and pages now link the compiled `output.css` and `theme.css` (matching the dynamic layout) instead of loading the Tailwind browser JIT from `cdn.tailwindcss.com`, include feed discovery links, and render the client's `_head_custom` / `_body_scripts_custom` hook partials

### Added
- **Full-page layouts**: a homepage or page layout template can set `@full_page = true` to render without the site header, main wrapper, and footer (for fixed-position landing pages)

### Security
- Session cookie is now `SameSite=Lax` and `HttpOnly`, and `Secure` in production
- Generated `.htaccess` sends `Strict-Transport-Security` on HTTPS responses, plus `X-Content-Type-Options`, `X-Frame-Options`, and `Referrer-Policy` on static files

---

## [0.3.5] - 2026-04-21

### Changed
- Development/test environment upgraded to Sinatra 4.2 and Rack 3.2 (`rackup` added). The gemspec still allows Sinatra 3 for consumers
- Error handlers made compatible with Rack 3 response access

---

## [0.3.4] - 2026-04-18

### Added
- `full_slug_path` column on pages with cascade updates, `resolve_page` helper, and vanity URLs for hierarchical pages (`/parent/child`)

### Fixed
- reCAPTCHA verification short-circuits on blank tokens and checks configuration first
- Backfill migration handles orphaned rows by defaulting to the slug
- Gitignore pattern for nested post HTML files

---

## [0.3.3] - 2026-04-12

### Changed
- README rewritten and documentation split into focused files under `docs/`

### Fixed
- `LocalAdapter#retrieve` uses `File.binread` to avoid a descriptor leak

---

## [0.3.2] - 2026-04-12

### Changed
- Static HTML moved to `slug/index.html` directory structure; `.htaccess` rewrite rules updated for nested slugs
- reCAPTCHA and the comment form only load when comments are enabled

### Security
- Path traversal guard and symlink-escape detection in static renderers

---

## [0.3.1] - 2026-04-10

### Fixed
- `rake v7cms:tailwind` now writes `output.css` to the project's `public/css/` directory instead of the gem's internal directory when run from a consuming project
- Converted iaatb landing page from `@apply` directives to plain CSS (no longer requires Tailwind browser JIT)

---

## [0.3.0] - 2026-04-09

### Changed
- **Replace Tailwind browser JIT with pre-compiled CSS** — eliminates 249KB render-blocking `@tailwindcss/browser` script. CSS is now pre-built at gem publish time using `tailwindcss-ruby` and shipped as `output.css` in the gem.
- Theme customization still works via `theme.css` (CSS custom properties regenerated at runtime when admin saves theme settings)
- `tailwindcss-ruby` is a development dependency — consumers who need to rebuild CSS with custom views add it to their own Gemfile

### Added
- `rake v7cms:tailwind` task for building Tailwind CSS (uses `.tmp/` subdirectory to avoid `noexec` `/tmp` on shared hosting)
- CSS injection sanitization on unauthenticated theme preview endpoint
- Editor min-height styles moved to admin/index.html where they belong

### Removed
- `@tailwindcss/browser` CDN dependency (was 249KB JS loaded on every page)
- `tailwind_browser` entry from CDN versions config

---

## [0.2.6] - 2026-04-08

### Fixed
- **Duplicate Cache-Control headers**: Disable `mod_expires` entirely — it runs after `mod_headers` so `Header unset` can't prevent it from adding conflicting `max-age` values on dynamic routes

---

## [0.2.5] - 2026-04-08

### Fixed
- **Duplicate Cache-Control headers**: Unset `mod_expires` headers before setting no-cache on FCGI responses — DreamHost was adding `max-age=600` alongside our `no-cache`, creating conflicting headers

---

## [0.2.4] - 2026-04-08

### Fixed
- **FCGI no-cache headers**: Use `REDIRECT_` prefix for env var set by `RewriteRule` — Apache renames `E=VAR` to `REDIRECT_VAR` after internal redirect, so dynamic routes were missing no-cache headers

---

## [0.2.3] - 2026-04-08

### Fixed
- **Static file performance**: Apache rewrite rules for `/js/`, `/css/`, `/patterns/`, `/posts/`, `/pages/` to serve from `public/` directly, bypassing FCGI/Rack (1,000ms+ TTFB → <50ms)
- **Cache headers**: Replaced blanket no-cache on all JS/CSS/HTML with tiered caching — 30-day for static assets, 1-hour for theme.css and HTML, no-cache only for FCGI responses
- **Root path caching**: Explicit rewrite for `/` so homepage gets proper no-cache headers via FCGI env var
- **Conflicting headers**: Set Sinatra `static_cache_control` to 1-hour to avoid Apache/Sinatra header conflicts
- **Phantom script**: Removed `/js/recaptcha.js` reference from post and comment templates (file never existed, caused 404)

### Added
- Gzip compression via `mod_deflate` for JS, CSS, WASM, JSON, SVG, and fonts
- Template content specs verifying rewrite rules, cache headers, and compression config

---

## [0.2.2] - 2026-04-05

### Fixed
- `rake v7cms:assets` no longer clobbers client-owned files in `public/js/` and `public/css/` — now uses file-level symlinks for gem assets while preserving client files in the same directories
- Old directory symlinks from previous versions are auto-migrated

---

## [0.2.1] - 2026-04-04

### Added
- **Template Hook Partials**: Convention-based `_head_custom.erb` and `_body_scripts_custom.erb` for client customization without modifying gem layout
- Tests for hook rendering and multi-path view override behavior

### Fixed
- Sinatra template resolution for hook partials (underscore prefix, `layout: false`)
- Hook partials added to gem-level views for proper template lookup

### Security
- Updated `json` gem to 2.19.3 (CVE-2026-33210: format string injection)
- Aligned gemspec json constraint with Gemfile to protect gem consumers

---

## [0.2.0] - 2026-03-23

### Added
- **Form Builder**: Custom forms with 9 field types, public rendering, reCAPTCHA v3 spam prevention, email notifications, submission management with CSV export
- `[form:slug]` shortcodes for embedding forms in page/post content
- 3 new models (Form, FormField, FormSubmission), 2 services (FormRenderer, FormMailer)

---

## [0.1.51] - 2026-03-21

### Fixed
- `css_class` lost when editing menu items — `flattenMenuItems` was not including it in flattened objects

---

## [0.1.50] - 2026-03-18

### Added
- **Menu Builder**: Admin UI for managing navigation menus with polymorphic page/post/custom links
- Two-level nesting with CSS-only dropdowns (no JS on public side)
- Menus baked into static HTML output via PostRenderer/PageRenderer
- 10 REST API endpoints for menu and item CRUD, reordering, public render
- Security: HTML escaping, URL allowlist, linkable_type validation

---

## [0.1.48] - 2026-03-14

### Added
- **Hierarchical Pages**: `nested=true` parameter on `GET /api/pages` returns tree structure with depth and nested children
- Admin UI tree view with expand/collapse, replacing flat table

### Fixed
- RuboCop lint issues and widened CDN rake task regex to match unpinned versions

---

## [0.1.47] - 2026-03-14

### Fixed
- Quill.js toolbar duplication on navigation — added proper cleanup on view change
- Comment pagination offset increment moved after successful fetch
- **CDN Version Management**: Centralized versions in `cdn_versions.rb`, pinned Alpine.js 3.14.9, Swagger UI 5.18.2, Tailwind 4.1.0
- Updated omniauth-google-oauth2 and omniauth-oauth2

---

## [0.1.46] - 2026-03-13

### Changed
- Upgraded minimum Ruby from 3.0 to 3.4 across gemspec, CI, and Dockerfiles
- Updated rack, nokogiri, and faraday for security fixes

---

## [0.1.45] - 2026-03-12

### Added
- **Editorial Workflow**: Three-state system (draft → ready → published) replacing boolean `published` flag. Published versions are frozen ContentVersion snapshots; editing auto-flips to draft while published version stays live.
- **Post Tags**: Managed tagging system with Tag model, PostTag join table, CRUD API, admin tag management, and page-level tag filtering
- **Gem Packaging**: Namespaced all models/services/helpers under `V7CMS::`, moved code to `lib/v7cms/`, added FileResolver for user-first path resolution, rake setup tasks

### Fixed
- Restored admin UI files accidentally deleted during workflow merge
- Post/page status not showing in admin UI (`workflow_state` → `status` field mismatch)

---

## [0.1.43] - 2026-01-05

### Changed
- Simplified blog post layouts to standard and minimal options (Phase 1)
- Removed unused magazine and full_width layout templates
- Updated admin UI layout picker to 2-column grid

### Fixed
- Prerelease versioning now uses next version (0.1.43.pre.X instead of 0.1.42.pre.X)

---

## [0.1.42] - 2025-12-30

### Added
- **CI/CD Enhancements**: Prerelease gem builds on PRs, MegaLinter integration
- Prerelease gems published to GitHub Packages for testing before merge
- RuboCop and ESLint linting in CI pipeline

---

## [0.1.41] - 2025-12-30

### Added
- **Content History**: Hybrid versioning system for posts and pages
  - Versionable concern with auto-versioning on save
  - ContentVersion model with validations and scopes
  - Version list, restore, and compare API endpoints
  - Admin UI version history panel with diff viewer
  - Cleanup rake task for expired auto-versions

---

## [0.1.38-0.1.40] - 2025-12-26

### Added
- **Image/Asset Uploads** (PR #60)
  - Upload API with file serving and optional transformations
  - Media Library modal for editor image insertion
  - Assets tab in admin UI with upload/browse/delete
  - Upload settings section with size limit and processing status
  - Rake task for importing existing uploads
  - Image processing gems (mini_magick, ruby-vips)

---

## [0.1.36-0.1.37] - 2025-12-08

### Added
- **Blog Post Layouts**: Selectable post layout templates (standard, minimal)
- **Admin Load More**: Pagination for posts and pages lists
- **Page Hero Images**: Optional hero_image_url field for pages

---

## 2025-11-29 - User Management UI

### Added (PR #39 - User Management UI)
- **Users Admin Tab**: New tab in admin interface for viewing and managing user accounts
  - User list displays avatar, name, email, provider badge, admin status, last login
  - Relative time formatting ("2 days ago", "Just now")
  - Search and filter capabilities
- **Admin Privilege Management**: Toggle switches to grant/revoke admin access
  - Safety guard: Cannot revoke your own admin access
  - Safety guard: Must maintain at least one admin at all times
- **Last Login Tracking**: New `last_login_at` column tracks user login timestamps
  - Updated on each OAuth callback
  - Displayed in admin user list
- **Users API**: 2 new endpoints
  - `GET /api/users` - List all users (admin only)
  - `PUT /api/users/:id` - Update user admin status (admin only)
- **Tests**: 11 new route tests for user management

### Changed (PR #39)
- Modified 5 files (+411 lines):
  - Migration: Add `last_login_at` to users table
  - app/cms.rb: User API endpoints with safety validations
  - admin/index.html: Users tab and user table UI
  - public/js/admin.js: fetchUsers, toggleUserAdmin, formatRelativeTime
  - spec/routes/users_spec.rb: New test file
- Test results: **500 examples, 0 failures** ✅

---

## 2025-11-28 - API Documentation and Theme Enhancements

### Added (PR #38 - OpenAPI/Swagger API Documentation)
- **Swagger UI**: Interactive API documentation at `/api/docs`
- **OpenAPI 3.0 Spec**: Dynamic specification at `/api-spec.json`
- **Documentation Coverage**: All 25+ API endpoints across 7 categories
  - Posts, Pages, Comments, Settings, Theme, Auth, Feeds
- **Schema Definitions**: Complete request/response schemas for all endpoints
- **New Files**: 20 files added
  - `app/docs/swagger_root.rb` - API metadata
  - `app/docs/schemas/*.rb` - Schema definitions (7 files)
  - `app/docs/paths/*.rb` - Path definitions (7 files)
  - `app/docs/api_docs.rb` - Main assembler module
  - `public/api-docs.html` - Swagger UI interface

### Changed (PR #38)
- Added swagger-blocks gem (~> 3.0) to Gemfile
- Added `/api/docs` and `/api-spec.json` routes to cms.rb
- Total: +1978 lines across 20 files
- Test results: **489 examples, 0 failures** ✅

### Added (PR #36 - Header and Footer Style Customization)
- **Header Styles**: 3 options (default, minimal, prominent)
  - `default`: Standard header with subtle shadow
  - `minimal`: Compact header with border, hides tagline
  - `prominent`: Larger header with emphasized shadow
- **Footer Styles**: 3 options (default, minimal, centered)
- **Database**: New columns `header_style` and `footer_style` in themes table
- **Live Preview**: Styles update in real-time via theme preview

### Changed (PR #36)
- Added fields to ThemeConfig with enum validation
- Updated layout.erb to apply dynamic classes
- Total: +67 lines, -6 lines

### Fixed (PR #37 - Header/Footer Style Fallback)
- Added fallback for missing `header_style`/`footer_style` columns
- Prevents errors when database hasn't been migrated yet

### Fixed (PR #35 - Theme Preview Rendering)
- Theme preview endpoint now renders actual HTML page
- Preview iframe displays correctly in admin interface

### Fixed (PR #34 - API Response Parsing)
- Fixed nested data extraction from API responses in admin.js
- Properly handles wrapped response objects

---

## 2025-11-27 - Admin Security and Error Handling

### Added (PR #31 - Admin Email Whitelist Security)
- **Email Whitelist**: `ADMIN_EMAILS` environment variable controls admin access
  - Comma-separated list of authorized email addresses
  - Validated at OAuth login (not just authorization)
- **Admin Field**: Boolean `admin` column on users table
  - Stored in database for fast authorization checks
  - Backfill migration sets existing users based on whitelist
- **Fail-Closed Security**: Application rejects all logins if `ADMIN_EMAILS` not configured
- **Access Denied Screen**: Clear UI for unauthorized login attempts
- **Startup Warning**: Console warning if `ADMIN_EMAILS` not set
- **Setup Validation**: setup.php displays configured admin emails

### Changed (PR #31)
- OAuth callback validates email against whitelist before creating session
- `require_login` helper checks admin field
- Updated .env.example to mark `ADMIN_EMAILS` as REQUIRED
- Total: +194 lines, -69 lines across 15 files
- Test results: **443 examples, 0 failures** ✅

### Fixed (PR #33 - Auth API User Object Extraction)
- Correctly extracts user object from nested auth API response
- Prevents undefined errors in admin.js

### Fixed (PR #32 - Admin API Error Handling)
- Added comprehensive error handling to all admin API calls
- Prevents Alpine.js crashes on API failures
- Graceful error messages for users

---

## 2025-11-27 - Commenting System

### Added (PR #30 - Commenting System + Comment Disabling)
- **Comment Model**: Self-hosted anonymous commenting with moderation queue
  - Database: comments table with post_id FK, author fields, content, IP, reCAPTCHA score
  - Validations: author_name/email required, email format, content max 5000 chars
  - Scopes: approved, pending, spam
- **reCAPTCHA v3 Integration**: Invisible bot protection
  - Score threshold: 0.5 (rejects likely bots)
  - Environment variables: RECAPTCHA_SITE_KEY, RECAPTCHA_SECRET_KEY
- **Public Comments API**:
  - `GET /api/posts/:id/comments` - List approved comments with pagination
  - `POST /api/posts/:id/comments` - Submit comment with reCAPTCHA verification
- **Admin Comments API**:
  - `GET /api/comments` - List all comments with status filter
  - `GET /api/comments/pending_count` - Pending count for badge
  - `PUT /api/comments/:id/approve` - Approve comment
  - `PUT /api/comments/:id/spam` - Mark as spam
  - `DELETE /api/comments/:id` - Delete permanently
- **Frontend Comment Display**:
  - Lazy loading: 20 comments per batch with "Load More"
  - Comment form with name, email, optional website
  - Success/error messaging
- **Admin Moderation Interface**:
  - Comments tab with pending count badge
  - Filter buttons: Pending, Approved, Spam
  - Actions: Approve, Mark as Spam, Delete
  - Shows metadata: author, email, website, reCAPTCHA score
- **Comment Disabling Controls**:
  - Global toggle: `settings.allow_comments` (site-wide)
  - Per-post toggle: `posts.comments_enabled`
  - AND logic: both must be true for comments to display
  - "Comments are closed" message when disabled
  - Existing approved comments remain visible

### Changed (PR #30)
- Total: +2108 lines, -927 lines
- New files: comment.rb, comments.js, comment specs
- Test results: **477 examples, 0 failures** ✅

---

## 2025-11-25 - Rate Limiting and Security Hardening

### Added (PR #29 - Rate Limiting Middleware)
- **Rack::Attack Middleware**: Rate limiting with FastCGI multi-process compatibility
  - rack-attack gem (~> 6.7)
  - FileStore cache for shared state across processes
  - Cache directory: ./tmp/rack-attack-cache
- **Rate Limits**:
  - General traffic: 100 requests/minute per IP (excludes /admin)
  - API writes: 20 requests/minute per IP for POST/PUT/DELETE
  - Login: 5 requests/minute per IP for /auth/* endpoints
- **IP Blocklist**: Configurable via BLOCKED_IPS environment variable
- **Custom 429 Response**: JSON format with Retry-After header
- **Rate Limiting Tests**: 11 comprehensive tests

### Changed (PR #29)
- Modified 6 files
- Dockerfile.apache: Fixed FastCGI compatibility issues
- Test results: **425 examples, 0 failures** ✅

---

## 2025-11-24 - Performance Optimization and Testing Improvements

### Added (PR #28 - Setting.instance Caching)
- **Thread-Safe In-Memory Caching**: Caching for Setting.instance
  - Double-checked locking pattern
  - `Setting.clear_cache!` method
  - `after_save` callback for automatic invalidation
- **Caching Tests**: 3 tests for caching behavior

### Changed (PR #28)
- Modified 3 files
- Test results: **414 examples, 0 failures** ✅

---

## 2025-11-24 - Admin Form Enhancements, Bug Fixes, and Complete Test Suite Fix

### Fixed (PR #27 - Remaining Test Failures)
- **custom_css Field Integration**: Added to ThemeConfig::FIELDS
- **Test Suite Completion**: Fixed all 17 remaining test failures
- Test results: **411 examples, 0 failures** ✅ (100% pass rate achieved)

### Fixed (PR #26 - Theme Test Updates)
- Updated field names: `line_height` → `line_height_base`, etc.
- Updated validation ranges and CSS variable names
- 51 test failures fixed (down from 67)

### Fixed (PR #25 - Quill Content Validation)
- Added Quill 'text-change' event listeners
- "Content is required" error no longer persists after adding content

### Added (PR #24 - Confirmation Dialogs)
- Enhanced multi-line confirmation dialogs for deletions
- Child page count warning for cascade deletes

### Added (PR #23 - Admin Form Validation)
- Client-side validation for all admin forms
- Debounced slug uniqueness checking
- Real-time validation feedback

---

## 2025-11-23 - Service Error Handling

### Added
- **Error Handling**: Comprehensive try/catch in all 4 service classes
- **Logger Integration**: Structured error logging with stack traces
- **Boolean Return Values**: Success/failure instead of exceptions
- **31 Error Scenario Tests**

---

## 2025-11-22 - Theme Customization Complete

### Added
- **Theme Model**: Singleton with 40+ configurable fields
- **ThemeConfig Module**: Centralized field definitions (382 lines)
- **ThemeGenerator Service**: CSS generation with custom properties
- **Theme API**: GET, PUT, POST reset, GET preview endpoints
- **Admin UI**: Theme tab with color pickers
- **Tailwind v4 Integration**: CDN with @theme directive

### Changed
- Switched from Tailwind CLI to v4 CDN
- Test count: 252 → 396 examples

---

## 2025-11-18 - Critical Fixes

### Fixed
- Feed route tests updated for dynamic generation
- Legacy feed URL redirect tests

### Added
- Foreign key constraint on `pages.parent_id`
- Circular reference validation in Page model
- N+1 query optimization for `Page#ancestors` using recursive CTE

### Changed
- Test count: 246 → 252 examples

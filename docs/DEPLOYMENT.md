# Deployment Guide

This guide covers deploying v7cms to production environments, including Docker and shared hosting (DreamHost, Bluehost, etc.).

## Table of Contents

- [Pre-Deployment Checklist](#pre-deployment-checklist)
- [Environment Configuration](#environment-configuration)
- [Docker Deployment](#docker-deployment)
- [Shared Hosting Deployment](#shared-hosting-deployment)
- [Post-Deployment](#post-deployment)
- [What is static and what reaches Ruby](#what-is-static-and-what-reaches-ruby)
- [Backup Strategy](#backup-strategy)
- [Troubleshooting](#troubleshooting)
- [Performance Optimization](#performance-optimization)
- [Maintenance](#maintenance)

---

## Pre-Deployment Checklist

Before deploying to production, ensure:

- [ ] All tests passing (`bundle exec rspec`)
- [ ] Environment variables configured
- [ ] OAuth credentials obtained (Google, GitHub)
- [ ] reCAPTCHA credentials obtained (for commenting system)
- [ ] Database migrations ready
- [ ] Production secrets generated
- [ ] ADMIN_EMAILS environment variable configured

---

## Environment Configuration

### Required Environment Variables

Create a `.env` file (or configure hosting environment variables):

```bash
# Application Environment
RACK_ENV=production

# Session Security
SESSION_SECRET=<generate-with-openssl-rand-hex-64>

# OAuth Authentication
GOOGLE_CLIENT_ID=<your-google-client-id>
GOOGLE_CLIENT_SECRET=<your-google-client-secret>
GITHUB_CLIENT_ID=<your-github-client-id>
GITHUB_CLIENT_SECRET=<your-github-client-secret>

# reCAPTCHA (for comment spam prevention)
RECAPTCHA_SITE_KEY=<your-recaptcha-site-key>
RECAPTCHA_SECRET_KEY=<your-recaptcha-secret-key>

# Admin Access Control
ADMIN_EMAILS=admin@example.com,editor@example.com

# The site address for feed links, the sitemap and share tags is the Site URL setting in the admin, not an environment variable.

# Optional: IP blocklist for rate limiting
BLOCKED_IPS=192.168.1.100,10.0.0.50
```

### Generate Secure Session Secret

```bash
ruby -e "require 'securerandom'; puts SecureRandom.hex(64)"
```

### Configure OAuth Providers

See the [README.md OAuth Configuration section](../README.md#oauth-configuration) for detailed setup instructions for Google and GitHub OAuth.

### Configure reCAPTCHA

1. Visit Google reCAPTCHA Admin: https://www.google.com/recaptcha/admin/create
2. Select **reCAPTCHA v3**
3. Add your domains (localhost for dev, yourdomain.com for production)
4. Copy Site Key and Secret Key to `.env`

**Note:** v7cms supports both standard reCAPTCHA v3 and reCAPTCHA Enterprise. If your Google account has been migrated to Enterprise, see the [reCAPTCHA Setup section in the Installation Guide](INSTALLATION.md#recaptcha-setup) for Enterprise-specific configuration.

**Rebuild after changing keys:** the reCAPTCHA site key is written into the pre-built pages, so after changing `RECAPTCHA_SITE_KEY` (or the enterprise variables) run `bundle exec rake v7cms:build`. A deploy that runs the build already does this.

---

## Docker Deployment

### Production Docker Setup

1. **Build the production image:**

```bash
docker build -t v7cms:production .
```

2. **Run the container:**

```bash
docker run -d \
  -p 80:9292 \
  -v $(pwd)/db:/app/db \
  -v $(pwd)/public:/app/public \
  -e RACK_ENV=production \
  -e SESSION_SECRET=<your-secret> \
  -e GOOGLE_CLIENT_ID=<id> \
  -e GOOGLE_CLIENT_SECRET=<secret> \
  -e GITHUB_CLIENT_ID=<id> \
  -e GITHUB_CLIENT_SECRET=<secret> \
  -e RECAPTCHA_SITE_KEY=<key> \
  -e RECAPTCHA_SECRET_KEY=<secret> \
  -e ADMIN_EMAILS=<email-list> \
  --name v7cms \
  v7cms:production
```

3. **Run database migrations:**

```bash
docker exec v7cms bundle exec rake db:migrate
```

4. **Build static files:**

```bash
docker exec v7cms bundle exec rake v7cms:assets
docker exec v7cms bundle exec rake v7cms:build
```

### Docker Compose Production

Create `docker-compose.prod.yml`:

```yaml
version: '3.8'
services:
  web:
    build: .
    ports:
      - "80:9292"
    volumes:
      - ./db:/app/db
      - ./public:/app/public
    environment:
      - RACK_ENV=production
      - SESSION_SECRET=${SESSION_SECRET}
      - GOOGLE_CLIENT_ID=${GOOGLE_CLIENT_ID}
      - GOOGLE_CLIENT_SECRET=${GOOGLE_CLIENT_SECRET}
      - GITHUB_CLIENT_ID=${GITHUB_CLIENT_ID}
      - GITHUB_CLIENT_SECRET=${GITHUB_CLIENT_SECRET}
      - RECAPTCHA_SITE_KEY=${RECAPTCHA_SITE_KEY}
      - RECAPTCHA_SECRET_KEY=${RECAPTCHA_SECRET_KEY}
      - ADMIN_EMAILS=${ADMIN_EMAILS}
    restart: unless-stopped
```

Deploy:

```bash
docker-compose -f docker-compose.prod.yml up -d
docker-compose -f docker-compose.prod.yml exec web bundle exec rake db:migrate
docker-compose -f docker-compose.prod.yml exec web bundle exec rake v7cms:assets
docker-compose -f docker-compose.prod.yml exec web bundle exec rake v7cms:build
```

---

## Shared Hosting Deployment

### Prerequisites

- SSH access to hosting account
- Ruby 3.x installed (or available via rbenv/rvm)
- Ability to run FastCGI applications
- Write access to web directory

### Deployment Steps

#### 1. FastCGI Gem

The `fcgi` gem is included in the Gemfile with `install_if` and installs automatically on shared hosting environments. No manual Gemfile editing is needed.

#### 2. Upload Files

```bash
# Via git (recommended)
git clone <your-repo-url> ~/yourdomain.com
cd ~/yourdomain.com

# Or via FTP/SFTP - upload all files except:
# - .git
# - db/*.db (development databases)
# - public/css/theme.css (will regenerate)
# - bin/tailwindcss (platform-specific)
```

#### 3. Install Dependencies

```bash
bundle install --deployment --without development test
```

#### 4. Configure Environment Variables

```bash
# Create .env file
cat > .env << 'EOF'
RACK_ENV=production
SESSION_SECRET=<your-generated-secret>
GOOGLE_CLIENT_ID=<your-id>
GOOGLE_CLIENT_SECRET=<your-secret>
GITHUB_CLIENT_ID=<your-id>
GITHUB_CLIENT_SECRET=<your-secret>
RECAPTCHA_SITE_KEY=<your-key>
RECAPTCHA_SECRET_KEY=<your-secret>
ADMIN_EMAILS=<admin-email-list>
EOF

chmod 600 .env
```

#### 5. Run Setup Script

Visit `https://yourdomain.com/setup.php` in your browser to:
- Auto-detect Ruby path
- Update shebang in `index.fcgi`
- Set correct permissions
- Self-delete for security

Or run manual setup (see [Manual Setup section](#manual-setup-alternative) below).

#### 6. Run Database Migrations

```bash
RACK_ENV=production bundle exec rake db:migrate
```

#### 7. Build Static Files

```bash
RACK_ENV=production bundle exec rake v7cms:assets
RACK_ENV=production bundle exec rake v7cms:build
```

Static files are generated at `public/index.html` (the home page), `public/posts/<slug>/index.html` and `public/pages/<full_slug_path>/index.html` (pages support nesting, e.g. `public/pages/parent/child/index.html`). Layout-template pages are built too. Once the Site URL is set in the admin settings, the feeds and the sitemap are built too (`public/feed/rss.built`, `public/feed/atom.built`, `public/sitemap.built`) and served at `/feed/rss`, `/feed/atom` and `/sitemap.xml`. With the Site URL blank, the feeds stay dynamic and their links use the request's host; there is no sitemap and no canonical or share tags. Under Apache, `/sitemap.xml` exists only once the Site URL is set and the site has been built. A built page is also served at its vanity URL (`/about` for `/pages/about`); regenerate `.htaccess` to get the rule. The not-found page is built as `public/404.built`. If the site keeps its own error pages in `error/` (`400`, `401`, `403`, `404` or `500`, as `.html`, `.shtml` or `.php`), the generated `.htaccess` points Apache at those files, which are served as they are (server-side includes work) and never changed by the build; regenerate `.htaccess` after adding or removing one. From 0.4.8, under Apache, a 404 that the app answers for a page (an unknown post, for example) is handed back to Apache when the generated `.htaccess` names the site's own `error/404.*`, so Apache serves that page with its server-side includes expanded, as it does for any other missing URL. API 404s stay JSON. From 0.4.12 the same is done for a 401: when a browser (a `GET` or `HEAD` whose `Accept` lists `text/html` and not `application/json`) asks for an `/api/` address without being logged in, and the generated `.htaccess` names the site's own `error/401.*`, the app hands the request back through a second reserved path (`/__v7cms_unauthorized__`, answered `401` by a rewrite rule) and Apache serves the site's 401 page with status 401. Without that page the app answers 401 with a small built-in HTML page; API clients (`*/*`, `application/json`, any other method) always get JSON. Regenerate `.htaccess` (`bundle exec rake v7cms:htaccess`) to get the new rule; until then Apache cannot answer the hand-back, so do it as part of the upgrade. From 0.4.13 a login the admin list refuses is handed back the same way through a third reserved path (`/__v7cms_forbidden__`, answered `403`) when the site has its own `error/403.*`, and a sign-in that did not complete (`/auth/failure`) is handed back to the 401 page; without those pages the app answers with small built-in pages. From 0.4.14 the 400 for a path that is not valid UTF-8 is handed back too (`/__v7cms_bad_request__`, answered `400`) when a browser asked and the site has its own `error/400.*`; otherwise it stays plain text. From 0.4.15 a 500 from the app is handed back too (`/__v7cms_server_error__`, answered `500`) when the site has its own `error/500.*`; API requests keep their own answer, and without the hand-back only a plain `error/500.html` is sent as it is.

### Taking the site offline

`bundle exec rake v7cms:offline` creates `offline.flag` in the project root. While it exists, Apache answers every request outside `error/` with `503`, a `Retry-After: 3600` header and the site's offline page: `error/503.html`, `.shtml` or `.php` if there is one, otherwise `error/offline.html`, otherwise Apache's own plain 503. `bundle exec rake v7cms:online` removes the file. The rule is in the generated `.htaccess` and is the first rewrite rule, so nothing else is served while the site is offline, the admin included, and it works when the app itself is broken. Flipping the switch needs no restart. The two tasks load nothing of the app; if Ruby or the bundle is broken too (a project `Rakefile` usually loads the gem before any task runs), make or remove the file by hand: `touch offline.flag`, `rm offline.flag`. A `.htaccess` generated before 0.4.16 has no such rule: regenerate it once. Under a server other than Apache the flag file changes nothing. A child page is served only at its full path (`/parent/child`); `/child` is a 404 unless you add a redirect for it. An old `/pages/child` link redirects (301) to the full path when exactly one published page has that slug.

#### 8. Configure OAuth Redirect URLs

Set OAuth callback URLs in your provider consoles:
- **Google**: `https://yourdomain.com/auth/google_oauth2/callback`
- **GitHub**: `https://yourdomain.com/auth/github/callback`

Note: Production URLs **must use HTTPS**.

#### 9. Verify Deployment

```bash
curl https://yourdomain.com/health
```

### Manual Setup (Alternative)

If `setup.php` doesn't work or you prefer manual configuration:

```bash
# SSH into your server
cd /path/to/v7cms

# 1. Find your Ruby path
which ruby

# 2. Update the shebang in index.fcgi (line 1)
# Change: #!/usr/bin/env ruby
# To:     #!/full/path/to/ruby

# 3. Make it executable
chmod +x index.fcgi

# 4. Remove setup.php for security
rm setup.php
```

### Apache .htaccess Configuration

The `.htaccess` file is auto-generated by `bundle exec rake v7cms:htaccess` and should not be hand-edited. It provides:

- Security rules (blocks access to `.rb`, `.db`, `.env`, and other sensitive files)
- Cache headers for static assets (CSS, JS, images)
- Static-first routing (serves pre-rendered HTML directly)
- FastCGI fallback for dynamic requests

### The FastCGI entry script

Apache starts `index.fcgi` (made once from the gem's template by `rake v7cms:setup`), and that script runs `V7CMS::FastCGI`. v7cms carries its own FastCGI handler because Rack 3 removed the one Rack used to ship and the `rackup` gem has none. It needs the `fcgi` gem, which is only loaded when the script runs, and it works with both Rack 2.2 and Rack 3.

`rake v7cms:setup` never overwrites an existing `index.fcgi` (your first line is a server-specific Ruby path, and the file is not in git), so after upgrading the gem run:

```bash
RACK_ENV=production bundle exec rake v7cms:fcgi
```

It rewrites `index.fcgi` from the template, **keeps the existing first line when that is a shebang** (`#!/home/user/.rbenv/versions/3.4.13/bin/ruby`), sets mode 0755, and replaces the file atomically so a running site never sees a half-written script. It prints whether it created, updated (with the old and new `v7cms-entry-script` numbers; `none` for a file from before the numbers) or left the file as it was. A file that is already current but not mode 0755 gets its mode fixed, and the task says so. A byte order mark before the first line is dropped, and a file that is not valid UTF-8 is replaced as a file with no number.

The new `index.fcgi` keeps the old one's owner and group (a server that runs scripts under suEXEC refuses a script owned by anyone else); if the task is run by an account that cannot set them, it stops and changes nothing. Before it replaces a different `index.fcgi`, the task saves the old one beside it as **`index.fcgi.bak`** (the original's permissions without any execute bit, so it cannot be run and is no more readable than the original was: 0644 for a 0755 script, 0600 for a 0700 one, and the original's group; an older copy is replaced only once the new one is complete, so a failure, such as a full disk, leaves it as it was) and prints that. If the copy's group cannot be set to the original's, the task stops and changes nothing. The name ends in `.bak` on purpose: the generated `.htaccess` answers 404 for names ending in `.bak` (and `.old`, `.orig`, `.save`, `.tmp` and others), whereas a name such as `index.fcgi.previous` would not be blocked, and Apache can take the `.fcgi` inside it as the handler. Delete the copy when you no longer need it. The task refuses to touch an `index.fcgi` that is a symbolic link: it says so and changes nothing, so update the file the link points to yourself. It always works on the current directory (the same project root as `rake v7cms:htaccess`), so run it from the site's root. `rake v7cms:setup` also prints a reminder when it finds an older script. **Restart the app processes afterwards** (`touch index.fcgi`, as in [Updating Dependencies](#updating-dependencies), or end the running `index.fcgi` processes) so the new script and handler are loaded; processes already running keep the old ones.

**When a response fails.** An error in the app before anything is written gives the client a plain `500`. If the failure comes after the response has started (the body breaks off midway), the status and headers are already sent, so the client sees a shortened body, not an error page; the error class, message and the first lines of the backtrace are in the web server's error log (written through the FastCGI error stream), and the process carries on with the next request. Only an interrupt, a signal, an exit or running out of memory ends the process. Header values are sent one line per line break (an empty value is sent as an empty value), with control characters removed, and a header is sent only when its name is an HTTP token (ASCII letters, digits and ``!#$%&'*+-.^_`|~``), so a name that is empty or holds a space, a colon, a slash, brackets, a control character or a non-ASCII byte is not sent. A streaming response body can also read the request body from the stream it is given. The request body is read in full (into a temporary file) the first time anything reads it, as Rack 2 requires and as Rack's own handler did, so a response cannot be started part-way through receiving a request.

**Uploads.** Form uploads were checked through the handler at 6 MB (multipart, under Apache mod_fcgid with the `fcgi` gem, on Rack 2.2 and Rack 3.2); the request body is read into a temporary file as the app asks for it.

A script newer than the installed gem falls back to Rack's own handler when Rack has one (Rack 2), and otherwise stops with a message to upgrade the gem. From 0.5.0 the gem requires Sinatra 4.2 and Rack 3, so the script must be this one (marked `v7cms-entry-script: 2`): refresh an older `index.fcgi` before upgrading the gem past 0.4.

---

## Post-Deployment

### 1. Verify Application

- [ ] Homepage loads: `https://yourdomain.com/`
- [ ] Admin panel accessible: `https://yourdomain.com/admin/`
- [ ] Health check passes: `https://yourdomain.com/health`
- [ ] OAuth login works (Google)
- [ ] OAuth login works (GitHub)
- [ ] Can create posts
- [ ] Can view posts on public site
- [ ] RSS/Atom feeds and `/sitemap.xml` accessible
- [ ] Static HTML files generated at `public/index.html` and in `public/posts/` and `public/pages/`

### 2. Create First Admin User

1. Navigate to `/admin/`
2. Sign in with Google or GitHub (email must be in ADMIN_EMAILS)
3. Verify admin panel access
4. Create your first post
5. Verify static HTML file generated

### 3. Security Hardening

- [ ] Ensure `.env` is not web-accessible (blocked by .htaccess)
- [ ] Verify OAuth credentials are correct
- [ ] Confirm HTTPS is enforced
- [ ] Review file permissions (644 for files, 755 for directories)
- [ ] Ensure `db/` directory is writable
- [ ] Verify `tmp/` directory exists and is writable (for rate limiting cache)
- [ ] Test that sensitive files (.rb, .db, .env) return 403 when accessed via web

### 4. Monitoring

Monitor application logs:

```bash
# Docker
docker-compose logs -f web

# Shared hosting
tail -f ~/logs/<domain>/http/error.log
```

Watch for:
- FastCGI process errors
- Database locking issues (SQLite)
- OAuth authentication failures
- Rate limiting triggers
- File permission errors

---

## What is static and what reaches Ruby

**Apache serves from files:** the home page, posts, pages and their vanity URLs, the feeds and the sitemap, the 404 page, uploads and their sized copies, and assets (CSS, JS, images).

**Reaches the app:** the admin and its API (`/admin`, `/api`), the comments list and submission, form submissions, login (`/auth`), `/health`, previews with a query string (for example the theme preview), and unknown `/posts/...` and `/pages/...` URLs, which the app hands back to Apache as 404.

**Measuring it.** The app writes one line per request it handles to `log/requests-YYYY-MM-DD.log` in the project (local date): time, method, path without the query string, status, and `handed-back` for a 404 or 401 handed to Apache. It records no IP address, user agent, referrer, query string or user. Files older than 30 days are deleted; set `V7CMS_REQUEST_LOG_DAYS=<days>` to keep them longer (a whole number; `0` keeps them forever; anything else falls back to 30 with a warning). Set `V7CMS_REQUEST_LOG=off` to turn it off. Keep `log/` out of git.

```bash
RACK_ENV=production bundle exec rake v7cms:stats                       # yesterday
RACK_ENV=production DATE=2026-12-25 DAYS=7 bundle exec rake v7cms:stats  # seven days ending on that date
```

It prints, per day, `reached Ruby N of M requests (P%)` (N from the request log, M from Apache's access log), then the ten paths that reached Ruby most often, with numeric ids shown as `:id` for `/api/` paths (a number elsewhere, such as a post slug, is shown as it is). On DreamHost the access logs are found in `~/logs/<domain>/https/` from the Site URL; pass `ACCESS_LOG=<file or directory>` otherwise. Without an access log the Ruby counts are still printed and the total is reported as unknown. The share should be small and stay small: a path that keeps appearing near the top is a candidate for being built as a file.

Both logs cut the day at the server's local time, so run `rake v7cms:stats` on the server (or with the same `TZ`). The default day is yesterday, because today's log is still being written. Apache rotates its log at about 01:00, so a day's lines are spread over the previous day's file, its own file and the undated `access.log`; the task reads all of them (never the numbered `access.log.0` copies) and counts each line by its own timestamp. If more requests reached Ruby than the access log holds for a day, the task says the access log looks incomplete instead of printing a share. The request log also records a logged-in admin's requests, including previews of unpublished posts by slug.

**Keeping the numbers.** The raw request logs are swept after 30 days, so save the per-day figures to a history file: `log/stats-history.tsv`. It is plain tab-separated text with a header line and one row per day, oldest first:

```
date	reached_ruby	total	share_percent
2026-12-25	5	100	5.0
```

It holds only dates and counts (no paths, addresses or anything about a visitor), so it is safe to keep forever, and the request log's clean-up never touches it. `total` and `share_percent` are empty when the total was unknown or the access log looked incomplete for that day; a day with no request log gets no row.

```bash
RACK_ENV=production DAYS=3 bundle exec rake v7cms:stats:record
```

`v7cms:stats:record` takes the same `DATE` (default yesterday), `DAYS` and `ACCESS_LOG` as `v7cms:stats`, saves one row per day, and prints the rows and the file's path. It can be run again: a row for a date it already holds is replaced, so running it daily with `DAYS=3` fills in a total that was not known the day before, but a row that already has a total is never replaced by one without (after the access log has rotated away, the good figure stays). Lines in the file it cannot read are kept as they are, after the header. The file is written to a temporary file and renamed, so a crash cannot leave half a file. To run it every day a few hours after midnight, add a line like this to the crontab (`crontab -e`):

```
17 4 * * * cd /path/to/site && RACK_ENV=production bundle exec rake v7cms:stats:record DAYS=3
```

Cron runs with a minimal environment, so `bundle` and the right Ruby are usually not found. Set up the Ruby version manager in the command itself, for example through a login shell: `17 4 * * * bash -lc 'cd /path/to/site && RACK_ENV=production bundle exec rake v7cms:stats:record DAYS=3'`. Check the file the next morning.

---

## Backup Strategy

### Database Backups

```bash
# Manual backup
cp db/cms.db db/backups/cms-$(date +%Y%m%d-%H%M%S).db

# Automated daily backup (add to crontab)
0 2 * * * cd /path/to/v7cms && cp db/cms.db db/backups/cms-$(date +\%Y\%m\%d).db

# Keep only last 30 days of backups
0 3 * * * find /path/to/v7cms/db/backups -name "cms-*.db" -mtime +30 -delete
```

### Full Application Backups

```bash
# Create full backup
tar -czf v7cms-backup-$(date +%Y%m%d).tar.gz \
  --exclude='*.log' \
  --exclude='tmp/*' \
  --exclude='.git' \
  /path/to/v7cms

# Upload to remote storage (example with rsync)
rsync -avz v7cms-backup-$(date +%Y%m%d).tar.gz \
  user@backup-server:/backups/v7cms/
```

### Restore from Backup

```bash
# Stop application (Docker)
docker-compose down

# Restore database
cp db/backups/cms-<timestamp>.db db/cms.db

# Restart application
docker-compose up -d

# Build static files (if needed)
docker exec v7cms bundle exec rake v7cms:build
```

---

## Troubleshooting

### Issue: 500 Internal Server Error

**Symptoms:** White page or generic server error

**Check:**
- Application logs
- File permissions
- Environment variables set correctly
- Database file writable
- Ruby path in shebang correct (shared hosting)

**Solution:**

```bash
# Check logs
tail -f logs/production.log

# Verify permissions
chmod 644 app/cms.rb
chmod 755 db/
chmod 644 db/cms.db

# Verify environment
env | grep RACK_ENV
env | grep SESSION_SECRET

# Test FastCGI directly (shared hosting)
./index.fcgi
```

### Issue: OAuth Login Not Working

**Symptoms:** Redirect loop, "redirect_uri_mismatch" error, or blank page after OAuth

**Check:**
- OAuth credentials correct in `.env`
- Redirect URLs match OAuth app settings exactly
- HTTPS enabled (required for production)
- ModSecurity not blocking requests

**Solution:**

```bash
# Verify environment variables
env | grep GOOGLE
env | grep GITHUB

# Check OAuth app settings in provider console
# Ensure redirect URLs include correct domain and protocol

# For DreamHost ModSecurity issues: use 'email' scope only
# See Security Notes in project documentation
```

### Issue: Admin Access Denied

**Symptoms:** User can log in but sees "Admin access denied" message

**Check:**
- `ADMIN_EMAILS` environment variable is set
- User's email matches one in the whitelist (exact match, comma-separated)
- User logged out and back in after ADMIN_EMAILS was updated

**Solution:**

```bash
# Verify ADMIN_EMAILS is set
env | grep ADMIN_EMAILS

# Check user's email in database
sqlite3 db/cms.db "SELECT email, admin FROM users;"

# Update user's admin status manually if needed
sqlite3 db/cms.db "UPDATE users SET admin = 1 WHERE email = 'user@example.com';"

# Or add email to ADMIN_EMAILS and have user re-login
```

### Issue: Static HTML Files Not Generated

**Symptoms:** Posts/pages don't appear on public site, 404 errors

**Check:**
- `public/posts/` and `public/pages/` directories exist
- Directories are writable
- ActiveRecord callbacks are firing
- Service classes return true

**Solution:**

```bash
# Create directories if missing
mkdir -p public/posts public/pages
chmod 755 public/posts public/pages

# Manually rebuild all files
bundle exec rake v7cms:build

# Verify files created
ls -la public/posts/
ls -la public/pages/

# Check the logs for failed builds (each failure is logged as "Static build failed for <path>")
grep "Static build failed" logs/production.log
```

### Issue: Comments Not Showing

**Symptoms:** Comment form visible but submissions fail or comments don't appear

**Check:**
- reCAPTCHA credentials configured
- Comment moderation queue (comments default to approved=false)
- JavaScript errors in browser console

**Solution:**

```bash
# Verify reCAPTCHA config
env | grep RECAPTCHA

# Check pending comments count
sqlite3 db/cms.db "SELECT COUNT(*) FROM comments WHERE approved = 0;"

# Approve all pending comments (testing only)
sqlite3 db/cms.db "UPDATE comments SET approved = 1;"

# Check browser console for reCAPTCHA errors
# Visit /admin/ and check moderation queue
```

### Issue: Rate Limiting Blocking Legitimate Users

**Symptoms:** Users getting 429 errors, "Rate limit exceeded" messages

**Check:**
- Rate limit thresholds in `config/rate_limit.rb`
- User behind proxy/NAT (same IP for many users)
- DDoS or bot attack

**Solution:**

```bash
# View rate limit cache
ls -la tmp/rack-attack-cache/

# Temporarily disable rate limiting (emergency only)
# Comment out Rack::Attack in app/cms.rb and restart

# Whitelist specific IPs in config/rate_limit.rb
# Add to safelist block:
# Rack::Attack.safelist_ip("1.2.3.4")

# Increase rate limits if needed
# Edit config/rate_limit.rb and restart application
```

### Issue: Database Locked

**Symptoms:** "SQLite3::BusyException: database is locked" errors

**Cause:** SQLite can't handle high concurrent writes

**Solution:**

- Reduce concurrent requests (not ideal)
- Consider PostgreSQL/MySQL for high traffic
- Add retry logic with exponential backoff (already implemented in app)
- Ensure only one write operation at a time

For high-traffic sites, migrate to PostgreSQL:

```bash
# See "Scaling to PostgreSQL" section below
```

---

## Performance Optimization

### Enable Gzip Compression

The included `.htaccess` already has gzip compression. Verify it's working:

```bash
curl -H "Accept-Encoding: gzip" -I https://yourdomain.com/
# Look for "Content-Encoding: gzip" in response headers
```

### Cache Static Assets

The `.htaccess` file includes cache headers for static assets:
- Built HTML files: revalidated on every load (`no-cache`; Apache answers 304 without starting Ruby)
- CSS/JS: 1 month cache
- Images: 1 year cache

### Database Optimization

```bash
# Optimize SQLite database (run monthly)
sqlite3 db/cms.db "VACUUM;"
sqlite3 db/cms.db "ANALYZE;"

# Check database size
ls -lh db/cms.db
```

### Static File Generation Performance

The CMS pre-renders the home page and all published posts and pages (including layout-template pages such as blog lists and portfolios) as static HTML. Apache serves these files directly, bypassing the Ruby application entirely for maximum performance. The home page is served from `public/index.html` by a rewrite rule in the generated `.htaccess` that applies only when the file exists and the request has no query string; the admin's theme preview keeps going to the app. When upgrading to 0.4.2, regenerate `.htaccess` (the deploy does this) and run `rake v7cms:build`, or the home page keeps being served dynamically. From 0.4.4 the feeds and the sitemap are built as files as well once the Site URL is set, and the page head gets canonical and share tags; set the Site URL in the admin settings after upgrading. From 0.4.3 a page is also served at its vanity URL (`/about`) from its built file; this also needs `.htaccess` regenerated. From 0.4.5 Apache starts the app only for the app's own prefixes (`/api`, `/auth`, `/forms`, `/upload`, `/health`, `/feed`, `/posts`, `/pages` and `/api-docs.html`); every other URL that is not a file, directory or built page gets the built `public/404.built` straight from Apache, so bots probing for `/wp-login.php` no longer start Ruby. Regenerate `.htaccess` and run `rake v7cms:build` after upgrading. Short slugs are gone: a child page is reachable only at its full path, an old `/pages/child` link redirects to the full path, but a bare `/child` needs an explicit redirect. From 0.4.9 uploads get sized copies under `upload/_sized`: after upgrading, run `rake v7cms:images:resize` once to make them for existing images (it skips what exists, deletes the old `upload/.cache`, and rebuilds the static site when it made copies); it needs ImageMagick, and `rake v7cms:install_migrations` and `rake db:migrate` for the focal point.

The builder renders each public path through the application, so a built file is exactly what the route returns. Saving a Setting, Theme, Menu, Form or Page rebuilds everything; saving a Post rebuilds that post (plus its old URL if the slug changed, or everything if a menu links to it), the home page and every layout-template page; changing a Tag or a post's tags rebuilds the home page and the layout-template pages. Rebuilds run once at the end of each admin request. With a Site URL set, a post change also rebuilds the feeds and the sitemap; without one they are not built and the app answers `/feed/*` and `/sitemap.xml` itself. Built files are ignored by git (`public/index.html`, `public/404.built`, `public/posts/`, `public/pages/`, `public/feed/`, `public/sitemap.built`); add `public/404.built` to an existing `.gitignore`.

Run `rake v7cms:build` on every deploy, and after bulk imports or any change made outside the admin (direct database edits, restored backups). It also removes `public/index.html` and every `index.html` under `public/posts` and `public/pages` that does not belong to the home page, a published post or a published page, including files placed there by hand.

`v7cms:build` prints the counts and each `FAILED:` path, and exits 1 if any path failed; an error raised by the build propagates. `v7cms:regenerate` runs the same build but never fails the deploy: it prints a warning for failed paths or for a raised error and exits 0, so it is the one to put in a deploy chain between `db:migrate` and the restart (`rake db:migrate && rake v7cms:regenerate && <restart>`); a path that failed to build keeps its previous file, or has none if it never had one, until the cause is fixed: `/posts/<slug>` and `/pages/<path>` are then served by the app, while a page's vanity URL (`/<path>`) answers 404. Both tasks load `.env` themselves, so the reCAPTCHA site key is in the built pages whatever `RACK_ENV` is. Failed paths are also logged as `Static build failed for <path>`.

```bash
bundle exec rake v7cms:build
```

---

## Scaling

### Moving to PostgreSQL/MySQL

For high-traffic sites, migrate from SQLite to PostgreSQL:

1. **Update Gemfile:**

```ruby
# Replace sqlite3 with:
gem 'pg', '~> 1.5'  # PostgreSQL
# OR
gem 'mysql2', '~> 0.5'  # MySQL
```

2. **Update config/database.yml:**

```yaml
production:
  adapter: postgresql
  database: v7cms_production
  username: <%= ENV['DB_USER'] %>
  password: <%= ENV['DB_PASS'] %>
  host: <%= ENV['DB_HOST'] %>
  pool: 5
```

3. **Export data from SQLite:**

```bash
sqlite3 db/cms.db .dump > dump.sql
```

4. **Import to PostgreSQL:**

```bash
# Create database
createdb v7cms_production

# Import data
psql v7cms_production < dump.sql

# Run migrations to ensure schema is current
RACK_ENV=production bundle exec rake db:migrate
```

5. **Update environment variables:**

```bash
DB_USER=postgres
DB_PASS=<password>
DB_HOST=localhost
```

### Load Balancing (Docker)

For horizontal scaling, use multiple containers behind a load balancer:

```yaml
# docker-compose.prod.yml
version: '3.8'
services:
  web:
    build: .
    deploy:
      replicas: 3
    environment:
      # ... same as above

  nginx:
    image: nginx:alpine
    ports:
      - "80:80"
    depends_on:
      - web
    volumes:
      - ./nginx.conf:/etc/nginx/nginx.conf:ro
```

Note: Shared database and file storage required for multi-instance deployment.

---

## Maintenance

### Regular Tasks

- [ ] **Weekly:** Database backups (automated via cron)
- [ ] **Monthly:** Review logs for errors and unusual activity
- [ ] **Monthly:** Database optimization (VACUUM, ANALYZE)
- [ ] **Quarterly:** Dependency updates (`bundle update`)
- [ ] **Quarterly:** Security audits
- [ ] **Annually:** Rotate OAuth credentials
- [ ] **Annually:** Review and update admin email whitelist

### Updating Dependencies

```bash
# Update gems
bundle update

# Run tests
bundle exec rspec

# Deploy update
git push production main

# Or for shared hosting:
ssh user@host
cd ~/yourdomain.com
git pull origin main
bundle install --deployment
RACK_ENV=production bundle exec rake db:migrate
# Re-link the gem's scripts and styles into public/ (see below), then regenerate
# .htaccess so template changes in the new gem version take effect
RACK_ENV=production bundle exec rake v7cms:assets
RACK_ENV=production bundle exec rake v7cms:htaccess
# Refresh index.fcgi from the gem's template (keeps its shebang), see "The FastCGI entry script"
RACK_ENV=production bundle exec rake v7cms:fcgi
# Rebuild the static pages so they load the new scripts
RACK_ENV=production bundle exec rake v7cms:build
# Touch index.fcgi to restart FastCGI
touch index.fcgi
```

`v7cms:assets` symlinks each file of the gem's `js/` and `css/` directories into `public/js` and `public/css`, and the `admin` directory into `public/admin` (it copies instead when symlinks are not allowed).

- **`public/admin` is replaced wholesale.** Unless it is already a link to the installed gem's `admin` directory, the task deletes whatever is at `public/admin` (`FileUtils.rm_rf`), including a real directory and anything you added to it by hand, and then links or copies the gem's directory in its place. Keep your own files out of `public/admin`.
- **In `public/js` and `public/css` the task only replaces links.** Each file the gem provides (`admin.js`, `admin-bar.js`, `comments.js` and `forms.js` in `js/`; `input.css` and `output.css` in `css/`) is handled one at a time. A link that already points at the installed gem's file is left alone. Any other link at that name, such as one into an older gem version's directory, is removed and relinked. A regular file at that name is skipped and left untouched. That includes a copy made by an earlier run that could not create links, so copied scripts stay at the version they were copied from. Files with other names, such as your own, are never touched.

Apache serves `/js/admin-bar.js`, `/js/comments.js` and `/js/forms.js` straight from `public/js`. A page view makes no request to the app: `admin-bar.js` is fetched only by a logged-in admin's browser (it carries the `v7cms_admin` cookie), comments load when scrolled near, and Google's reCAPTCHA script loads when a form is first used. After upgrading the gem, run `bundle exec rake v7cms:assets` and then `bundle exec rake v7cms:build`. Where `public/js` holds links this refreshes them, but where it holds copied files the task does not update them, and the site keeps serving the previous version's scripts, so script fixes in the new version (such as the comment fixes in 0.4.1) do not reach visitors. The built pages request the scripts with `?v=<gem version>`, so browsers fetch the new copy once the files are updated.

To refresh copied assets safely:

1. Run `ls -l public/js public/css`. A line starting with `l` and ending in `-> /path/to/gem/...` is a link; a line starting with `-` is a regular file (a copy, or a file of your own).
2. Delete only the regular files whose names are ones the gem provides: `public/js/admin.js`, `public/js/admin-bar.js`, `public/js/comments.js`, `public/js/forms.js`, `public/css/input.css` and `public/css/output.css`. Leave every other file, and any of these names you edited on purpose, alone.
3. Run `bundle exec rake v7cms:assets` again. It recreates the deleted files as links (or fresh copies where links are not allowed), then run `bundle exec rake v7cms:build`.

`public/admin` needs no manual step: the task removes and relinks or recopies it on every run unless it is already a correct link.

### Monitoring Checklist

- [ ] Application responding to requests
- [ ] OAuth login working
- [ ] Database queries executing successfully
- [ ] Static files generating correctly
- [ ] Disk space adequate (logs, database, backups)
- [ ] Error rate within acceptable range
- [ ] Rate limiting not blocking legitimate users

---

## Production Checklist

Before going live:

- [ ] All tests passing (`bundle exec rspec`)
- [ ] Environment variables configured and secured
- [ ] OAuth apps registered with production URLs
- [ ] reCAPTCHA configured with production domain
- [ ] ADMIN_EMAILS whitelist configured
- [ ] HTTPS enforced
- [ ] Database migrations run
- [ ] Static files built (`rake v7cms:build`)
- [ ] Backups configured and tested
- [ ] Monitoring in place
- [ ] Error logging configured
- [ ] `.env` file has 600 permissions
- [ ] Sensitive files blocked by `.htaccess`
- [ ] Session secret is strong (64+ characters)
- [ ] Rate limiting tested and tuned
- [ ] FastCGI/Docker deployment tested
- [ ] Rollback procedure documented and tested

---

## Support

For deployment issues:

1. Check logs for error messages
2. Review this troubleshooting section
3. Check [README.md](../README.md) for configuration help
4. Open GitHub issue with details if problem persists

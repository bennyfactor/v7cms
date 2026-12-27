# Architecture

## Overview

v7cms is a Ruby/Sinatra CMS distributed as a gem. It uses ActiveRecord with SQLite, OmniAuth for authentication, and Alpine.js for the admin interface. Published content is rendered to static HTML files for performance.

## Project Structure

```
v7cms/
├── lib/
│   ├── v7cms.rb                    # Main gem entry point
│   └── v7cms/
│       ├── application.rb          # V7CMS::Application (Sinatra app, all routes)
│       ├── fastcgi.rb              # V7CMS::FastCGI: the FastCGI handler index.fcgi runs (Rack 2.2 and 3.2; derived from Rack 2's, see LICENSE-rack.txt)
│       ├── file_resolver.rb        # User-first path resolution
│       ├── version.rb              # Gem version
│       ├── config/
│       │   └── theme_fields.rb     # ThemeConfig module (field definitions)
│       ├── models/
│       │   ├── asset.rb            # File upload records
│       │   ├── comment.rb          # Post comments with moderation
│       │   ├── content_version.rb  # Version history (polymorphic)
│       │   ├── form.rb             # Form builder definitions
│       │   ├── form_field.rb       # Form field definitions
│       │   ├── form_submission.rb  # Form submission data
│       │   ├── menu.rb             # Navigation menus
│       │   ├── menu_item.rb        # Menu entries (nested)
│       │   ├── page.rb             # Static pages (hierarchical)
│       │   ├── post.rb             # Blog posts
│       │   ├── post_tag.rb         # Post-tag join table
│       │   ├── redirect.rb         # URL redirects
│       │   ├── setting.rb          # Site settings (singleton)
│       │   ├── tag.rb              # Content tags
│       │   ├── theme.rb            # Theme settings (singleton)
│       │   └── user.rb             # OAuth users
│       ├── helpers/
│       │   ├── auth_helper.rb      # Authentication (current_user, require_login)
│       │   ├── cdn_helper.rb       # CDN asset URL helpers
│       │   ├── form_helper.rb      # Form rendering helpers
│       │   ├── menu_helper.rb      # Menu rendering helpers
│       │   └── theme_style_helper.rb # Theme header/footer style classes
│       ├── services/
│       │   ├── entry_script.rb     # Behind rake v7cms:fcgi: refreshes index.fcgi from the template, keeping its shebang
│       │   ├── feed_generator.rb   # RSS/Atom feed generation
│       │   ├── form_mailer.rb      # Form submission email notifications
│       │   ├── form_renderer.rb    # Public form HTML rendering
│       │   ├── gravatar_service.rb # Gravatar URL generation
│       │   ├── htaccess_generator.rb # Apache .htaccess generation
│       │   ├── image_variants.rb     # Pre-made sized copies in upload/_sized (optional, ImageMagick)
│       │   ├── request_history.rb  # Behind rake v7cms:stats:record: per-day figures kept in log/stats-history.tsv
│       │   ├── request_log.rb      # One line per request in log/requests-YYYY-MM-DD.log (Rack middleware)
│       │   ├── request_stats.rb    # Behind rake v7cms:stats: share of requests that reached Ruby
│       │   ├── static_site.rb      # Static site builder (build_all, build paths)
│       │   ├── static_site/        # Change map, manifest, renderer, writer
│       │   ├── storage/            # File storage adapters
│       │   └── theme_generator.rb  # CSS generation from theme settings
│       ├── views/                  # Default ERB templates
│       │   └── layouts/homepage/   # Homepage layout templates
│       ├── public/                 # Default static assets (admin UI, JS, CSS)
│       └── tasks/
│           ├── v7cms.rake          # Setup, migration, regeneration tasks
│           └── tailwind.rake       # Tailwind CSS CLI management
├── app/
│   ├── cms.rb                      # Backward compatibility aliases
│   └── docs/                       # OpenAPI/Swagger documentation
├── config/
│   └── database.yml                # Database configuration
├── db/
│   └── migrate/                    # ActiveRecord migrations
├── public/                         # Development static assets
├── spec/                           # Test suite (1213 tests)
├── v7cms.gemspec
├── Dockerfile
├── docker-compose.yml
├── Gemfile
└── config.ru
```

## File Resolver

When used as a gem, `V7CMS::FileResolver` provides user-first path resolution:

1. **Project files** (e.g., `./views/layout.erb`) take priority
2. **Gem files** (e.g., `lib/v7cms/views/layout.erb`) serve as fallback

This applies to views, public assets, and configuration files. You can override any single template without copying the entire views directory.

## Homepage Layouts

Built-in layout templates selectable via admin Settings:

| Layout | Description |
|--------|-------------|
| `blog_list` | Traditional blog format (default) |
| `blog_grid` | Grid layout with cards |
| `hero_grid` | Featured post hero + grid |
| `magazine` | Magazine-style layout |
| `minimal` | Clean, text-focused |
| `portfolio` | Visual portfolio grid |
| `landing` | Marketing landing page |

Custom layouts can be added at `views/layouts/homepage/_name.erb`. A layout that sets `@full_page = true` is rendered without the site header, main wrapper, and footer.

## Request Flow

1. **Apache** — serves built files and real files itself, answers 404 for any path outside the app's prefixes (`api`, `auth`, `forms`, `upload`, `health`, `feed`, `posts`, `pages`, and `/api-docs.html`) with the built `public/404.built`, and starts the app only for those prefixes
2. **Static assets** — served directly from `public/`
3. **Redirect check** — `before` filter checks non-reserved paths against redirect database
4. **Public routes** — `GET /`, `/posts/:slug`, `/pages/*`, `/feed/*`, `/sitemap.xml`, `/forms/:slug`
5. **API routes** — `/api/*` JSON endpoints, session-authenticated
6. **Auth routes** — `/auth/*` OmniAuth OAuth flows
7. **Admin panel** — `/admin/` serves the Alpine.js SPA
8. **404 handler** — checks redirects again, then serves custom error page or ERB template

### Sized copies of uploads

When ImageMagick is installed, uploading a JPEG, PNG or WebP also writes `w480`, `w960`, `w1280` (width, never upscaled) and `sq320` (square) copies to `upload/_sized/<size>/<storage_key>`; the square is cropped around the image's focal point when one is set (set in the admin media library), and around the centre otherwise. Copies keep the ICC colour profile and drop other metadata. Originals are never touched. `rake v7cms:images:resize` backfills existing uploads (`FORCE=1` remakes all) and rebuilds the static site. The `/upload/*` route only serves existing files and ignores query parameters.

## Static Site Builds

The home page, published posts and published pages (standard pages and layout-template pages) are pre-built as static files (`public/index.html`, `public/posts/<slug>/index.html`, `public/pages/<full_slug_path>/index.html`) so Apache can serve them without starting the Ruby application.

`V7CMS::StaticSite` builds these files by rendering each public path through the application's own routes, as an anonymous visitor. A built file is therefore exactly what the route returns, and the two cannot drift apart. A 200 response is written to its file; a 404, a 410 or a redirect (301, 302, 307, 308) removes the file, so unpublishing, deleting or redirecting needs no special case. Any other status is logged as a failure and the existing file is kept. Writes go to a unique temporary file and are renamed into place, and paths are checked to stay inside `public/posts` or `public/pages`, or to be `public/index.html`, `public/404.built`, `public/feed/rss.built`, `public/feed/atom.built` or `public/sitemap.built` themselves. Nothing else at the top level of `public/` (`admin/`, `js/`, `css/`, `patterns/`) is ever written or deleted.

Only paths that the generated `.htaccess` rewrite rules would serve from a file are built: a post slug must not contain a dot, slash, `?` or `#`, and a page's full slug path must be lowercase letters, digits and hyphens. A post or page that does not fit is not written to disk and is served dynamically. The home page is served from `public/index.html` by a rewrite rule that applies only when the file exists and the request has no query string, so the admin's theme preview (`/?theme_preview=1&...`) still goes to the app. A page is also served at its vanity URL (`/about` for `/pages/about`) from the same file, by a rewrite rule that skips the app's own prefixes (`api`, `auth`, `admin`, `feed`, `health`, `posts`, `pages`, `forms`, `upload`, `js`, `css`, `patterns`, `public`) and real files. Redirects still win. A child page has no short URL: `/child` is a 404 unless a redirect points it at `/parent/child`. The one exception is an old `/pages/child` link: the app answers it with a 301 to `/pages/parent/child` when exactly one published page has that slug (an ambiguous slug, or one no published page has, is a 404). The app issues this redirect only; nothing is built at the short URL. The short-slug fallback of earlier versions is removed.

The not-found page is built as `public/404.built` (not `404.html`, so a file of that name the site keeps is left alone) from the route `/404.html`, which renders the same page a missing URL gets (the app answers that route 404 to visitors and 200 to the builder). It shows the menus, theme and settings but no post data, so a site-wide change rebuilds it and a post change does not. The generated `.htaccess` sends a request to the app only when it starts with one of the app's prefixes (`HtaccessGenerator::APP_PREFIXES`) or is `/api-docs.html`; any other path that is not a file or directory is answered 404 by Apache with `ErrorDocument 404 /public/404.built`, without starting Ruby. Until the site has been built Apache uses its own plain 404. A spec checks that every route the app defines is covered by the prefixes or by a listed exemption.

An ordinary page view makes no request to the app. Admin-only parts load after the page: logging in sets a `v7cms_admin=1` cookie (a hint only, never read by the server), and a small script at the end of each page loads `/js/admin-bar.js` only when that cookie is present. The bar script asks `/api/auth/me` once and shows a floating bar with the admin and edit links, or removes a stale cookie. The built `<body>` of a post or page carries `data-v7cms-type` and `data-v7cms-id` for the edit link. `comments.js` fetches comments when the comments section nears the viewport, and `comments.js` and `forms.js` load Google's reCAPTCHA script when a form is first used, so neither reaches the app or Google on a plain view.

When the Site URL setting is set, the RSS and Atom feeds and the sitemap are built too (`public/feed/rss.built`, `public/feed/atom.built`, `public/sitemap.built`) and served by rewrite rules at `/feed/rss`, `/feed/atom` and `/sitemap.xml`. These files end in `.built` so that no built file has the path of a URL the app routes (Sinatra would serve the file before running the route); the rules set their content type. Without a Site URL they are not built, and the app answers those URLs dynamically. The same setting turns on the canonical, Open Graph and Twitter tags in the head of the home page, posts and pages. They are built only from the setting and the route's canonical path (never the request), so built files stay equal to dynamic responses.

Builds are serialised across processes and threads with an exclusive lock on `public/.static-build.lock`, held while a build renders and writes, so a build cannot write a page it rendered before another build removed it. If the lock cannot be taken, the build runs without it and logs an error.

Models include `V7CMS::StaticSiteTracked` and report each committed change (Comment reports only the changes listed below, through its own hook) to a change map, which decides what to rebuild:

| Changed record | Rebuilds |
|----------------|----------|
| Setting, Theme, Menu, MenuItem, Form, FormField, Page | Everything (including `public/404.built`) |
| Post | The post itself, plus its old URL when the slug changed (the old file is removed), the home page, every published layout-template page, and the feeds and sitemap (when the Site URL is set) |
| Tag, PostTag | The home page and every published layout-template page |
| Post that a menu links to | Everything |
| Comment, only when it becomes or stops being publicly listed (approved and not spam), or a listed comment is created, destroyed or moved to another post | The comment's post, and every other post it was listed on during the same transaction (for example the one it left in a move). A new unapproved comment rebuilds nothing |

Layout-template pages (`blog_list`, `portfolio`, and so on) and the home page list posts and child pages, showing each item's published title and content. A saved draft edit does not change them until it is published.

During an admin request, changes are collected and built once at the end of the request (`StaticSite.begin_request` / `end_request`). Reordering a menu, which commits one record per item, produces a single rebuild. A build failure is logged and never fails the request.

`rake v7cms:build` runs a full build and also prunes: it deletes any owned file (`public/index.html`, `public/404.built`, `public/feed/rss.built`, `public/feed/atom.built`, `public/sitemap.built`, or an `index.html` under `public/posts/` or `public/pages/`) that no current output corresponds to, including files placed there by hand. Run it on every deploy. It exits 1 if any path fails to build. `rake v7cms:regenerate` runs the same build and prints the same output, but only warns about failures and exits 0, so deploy scripts that chain it between `db:migrate` and a restart keep going. Both tasks load the project's `.env` before building, whatever `RACK_ENV` is.

The footer copyright year is built in as fallback text inside `<span data-current-year>`, and a small inline script replaces it with the browser's current year, so built pages do not freeze it.

## Database Schema

### users

| Column | Type | Description |
|--------|------|-------------|
| email | string | OAuth email |
| name | string | Display name |
| provider | string | OAuth provider |
| uid | string | Provider user ID |
| avatar_url | string | Profile image URL |
| admin | boolean | Admin access flag |
| last_login_at | datetime | Last login timestamp |

### posts

| Column | Type | Description |
|--------|------|-------------|
| title | string | Post title |
| slug | string | URL identifier (unique) |
| content | text | HTML content |
| status | string | Editorial status (draft/ready) |
| published_version_id | integer | FK to published content_version |
| comments_enabled | boolean | Allow comments on this post |

### pages

| Column | Type | Description |
|--------|------|-------------|
| title | string | Page title |
| slug | string | URL identifier (unique) |
| content | text | HTML content |
| status | string | Editorial status |
| published_version_id | integer | FK to published content_version |
| page_type | string | Layout type (standard, portfolio, blog_grid, etc.) |
| content_source | string | Source for layout items (children, posts) |
| content_filter_tag_id | integer | FK to tag for filtering layout content |
| items_limit | integer | Max items to display |
| hero_image_url | string | Optional hero/thumbnail image URL |
| parent_id | integer | Parent page FK |
| position | integer | Sort order |

### comments

| Column | Type | Description |
|--------|------|-------------|
| post_id | integer | Parent post FK |
| author_name | string | Commenter name |
| author_email | string | Commenter email |
| author_url | string | Optional website |
| content | text | Comment text |
| ip_address | string | Submitter IP |
| recaptcha_score | float | reCAPTCHA score |
| approved | boolean | Moderation status |
| spam | boolean | Spam flag |

### settings (singleton)

Site configuration: title, tagline, author, welcome text, footer, SEO metadata, contact info, display options, comment settings, layout preferences, max upload size.

### themes (singleton)

40+ CSS properties organized by category: brand colors, neutrals, text hierarchy, interactive states, typography, layout/spacing, effects, and custom CSS. See [THEME.md](THEME.md) for full reference.

### tags

| Column | Type | Description |
|--------|------|-------------|
| name | string | Tag name (unique) |
| slug | string | URL-safe identifier |

### post_tags

Join table: `post_id`, `tag_id`.

### redirects

| Column | Type | Description |
|--------|------|-------------|
| short_path | string | URL path (unique) |
| target_path | string | Redirect destination |

### menus

| Column | Type | Description |
|--------|------|-------------|
| name | string | Menu name |
| slug | string | URL-safe identifier |
| location | string | Display location (header, footer, etc.) |
| menu_items_count | integer | Counter cache |

### menu_items

| Column | Type | Description |
|--------|------|-------------|
| menu_id | integer | Parent menu FK |
| label | string | Display text |
| link_type | string | Link type (custom, page, post) |
| linkable_type | string | Polymorphic type |
| linkable_id | integer | Polymorphic ID |
| url | string | Custom URL |
| target | string | Link target (_blank, etc.) |
| parent_id | integer | Parent item FK (nesting) |
| position | integer | Sort order |
| css_class | string | Optional CSS class |

### forms

| Column | Type | Description |
|--------|------|-------------|
| name | string | Form name |
| slug | string | URL-safe identifier (unique) |
| description | text | Form description |
| submit_button_text | string | Submit button label |
| success_message | string | Post-submission message |
| notification_email | string | Email for notifications |
| store_submissions | boolean | Store submissions in database |
| send_notifications | boolean | Send email notifications |
| require_recaptcha | boolean | Require reCAPTCHA verification |
| recaptcha_threshold | float | Minimum reCAPTCHA score |
| spam_behavior | string | What to do with spam (store/reject) |
| published | boolean | Publicly accessible |

### form_fields

| Column | Type | Description |
|--------|------|-------------|
| form_id | integer | Parent form FK |
| field_type | string | Input type (text, email, textarea, select, checkbox, etc.) |
| name | string | Field name |
| label | string | Display label |
| placeholder | string | Placeholder text |
| help_text | string | Help text |
| required | boolean | Required field |
| options | text | JSON options (for select/radio) |
| validation_rules | text | JSON validation rules |
| position | integer | Sort order |

### form_submissions

| Column | Type | Description |
|--------|------|-------------|
| form_id | integer | Parent form FK |
| data | text | JSON submission data |
| ip_address | string | Submitter IP |
| recaptcha_score | float | reCAPTCHA score |
| spam | boolean | Spam flag |

### assets

| Column | Type | Description |
|--------|------|-------------|
| filename | string | Stored filename |
| original_filename | string | Upload filename |
| content_type | string | MIME type |
| file_size | integer | Size in bytes |
| storage_key | string | Storage path |
| width | integer | Image width (if applicable) |
| height | integer | Image height (if applicable) |
| alt_text | string | Alt text |
| uploaded_by_id | integer | Uploader user FK |

### content_versions

| Column | Type | Description |
|--------|------|-------------|
| versionable_type | string | Polymorphic type (Post/Page) |
| versionable_id | integer | Polymorphic ID |
| version_number | integer | Sequential version number |
| title | string | Title at time of version |
| content | text | Content at time of version |
| created_by_id | integer | Author user FK |
| version_type | string | auto or manual |
| note | string | Optional version note |

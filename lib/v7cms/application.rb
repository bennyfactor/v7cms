# frozen_string_literal: true

require 'sinatra/base'
require 'sinatra/activerecord'
require 'json'
require 'nokogiri'
require 'securerandom'
require 'omniauth'
require 'omniauth-google-oauth2'
require 'omniauth-github'

module V7CMS
  # Main Sinatra application class
  # Contains all routes, configuration, and helpers for the v7cms application
  class Application < Sinatra::Base
    # Register Sinatra::ActiveRecord if available (not in test model-only context)
    register Sinatra::ActiveRecord if defined?(Sinatra::ActiveRecord)

    # Database configuration - load from YAML
    # Priority: 1. Project config/database.yml, 2. Gem config/database.yml
    configure do
      db_config_path = V7CMS.file_resolver.resolve('config/database.yml')
      db_config_path ||= File.join(V7CMS.gem_root, 'config', 'database.yml')

      if File.exist?(db_config_path)
        set :database_file, db_config_path
      end
    end

    # Include helpers
    helpers V7CMS::AuthHelper
    helpers V7CMS::CdnHelper
    helpers V7CMS::MenuHelper
    helpers V7CMS::FormHelper
    helpers V7CMS::ThemeStyleHelper
    helpers V7CMS::ResponsiveImagesHelper

    # Enable sessions for authentication
    enable :sessions
    set :session_secret, ENV.fetch('SESSION_SECRET', SecureRandom.hex(32))
    # SameSite=Lax keeps the admin session off cross-site POSTs while still
    # sending the cookie on the OAuth callback (a top-level GET navigation).
    # Secure is only enforced in production so local HTTP development works.
    set :sessions, secure: ENV['RACK_ENV'] == 'production', same_site: :lax, httponly: true

    # Serve static files from public directory
    # Priority: 1. User's project (public/), 2. Gem public (lib/v7cms/public/), 3. Fallback (public/ for backward compatibility)
    configure do
      public_path = V7CMS.file_resolver.resolve('public')
      if public_path
        set :public_folder, public_path
      else
        # Fallback to public/ for backward compatibility during migration
        fallback_public = File.join(V7CMS.gem_root, 'public')
        set :public_folder, fallback_public
      end
      set :static, true
      set :static_cache_control, [:public, { max_age: 3600 }]
    end

    # Set views directories (supports multiple paths for user overrides)
    # Priority: 1. User's project (views/), 2. Gem views (lib/v7cms/views/)
    # User can add custom layouts in their views/ folder without copying all gem views
    configure do
      views_paths = V7CMS.file_resolver.resolve_all('views')
      if views_paths.empty?
        # Fall back to the gem's bundled views
        views_paths = [File.join(V7CMS.gem_root, 'lib', 'v7cms', 'views')]
      end
      # Store all paths for multi-path template lookup
      set :views_paths, views_paths
      # Set primary views path (required by Sinatra for default behavior)
      set :views, views_paths.first
    end

    # Override find_template to search multiple view paths
    # This allows users to add custom layouts without copying all gem views
    def find_template(views, name, engine)
      # Get all configured view paths
      all_views = settings.views_paths || [views]

      all_views.each do |view_path|
        super(view_path, name, engine) do |file|
          return yield(file) if File.exist?(file)
        end
      end

      # If not found in any path, yield the default path for error handling
      yield ::File.join(views, "#{name}.erb")
    end

    # Rack::Protection middleware with its default set minus these three, which
    # need a session or token. Skipped in test; Sinatra's own built-in
    # protection (`set :protection`) applies separately in every environment.
    PROTECTION_OPTIONS = { except: [:session_hijacking, :remote_token, :authenticity_token] }.freeze
    # Outermost of the app's own middleware, so rate-limit and protection
    # answers are logged too. See V7CMS::RequestLog::Middleware.
    use V7CMS::RequestLog::Middleware

    use Rack::Protection, **PROTECTION_OPTIONS unless ENV['RACK_ENV'] == 'test'

    # Rate limiting (disabled in test to avoid test pollution)
    unless ENV['RACK_ENV'] == 'test'
      rate_limit_config = V7CMS.file_resolver.resolve('config/rate_limit.rb')
      if rate_limit_config
        require rate_limit_config
        use Rack::Attack
      end
    end

    # Security check: Warn if ADMIN_EMAILS not configured
    configure do
      if ENV['ADMIN_EMAILS'].nil? || ENV['ADMIN_EMAILS'].strip.empty?
        warn "=" * 80
        warn "WARNING: ADMIN_EMAILS environment variable is not set!"
        warn "Admin login is DISABLED until you configure authorized emails."
        warn "Add to .env file: ADMIN_EMAILS=your-email@example.com"
        warn "=" * 80
      end
    end

    # OmniAuth configuration - POST only, so a link prefetcher cannot start
    # the flow (and regenerate the OAuth state) behind the user's back. The
    # default request_validation_phase (AuthenticityTokenProtection) checks
    # the authenticity_token the login forms fetch from /api/auth/csrf.
    OmniAuth.config.allowed_request_methods = [:post]

    use OmniAuth::Builder do
      # Google OAuth - only request email to avoid ModSecurity blocking 'profile' keyword.
      # The OAuth state parameter is enforced on callback (login CSRF protection),
      # same as GitHub; it relies on the session cookie surviving the round trip,
      # which SameSite=Lax allows for the top-level GET callback.
      provider :google_oauth2,
        ENV['GOOGLE_CLIENT_ID'],
        ENV['GOOGLE_CLIENT_SECRET'],
        {
          scope: 'email',
          prompt: 'select_account'
        }

      # GitHub OAuth
      provider :github,
        ENV['GITHUB_CLIENT_ID'],
        ENV['GITHUB_CLIENT_SECRET'],
        scope: 'user:email'
    end

    # OmniAuth failure handling
    OmniAuth.config.on_failure = Proc.new do |env|
      OmniAuth::FailureEndpoint.new(env).redirect_to_failure
    end

    # Initialize theme CSS on startup if it doesn't exist
    configure do
      theme_css_path = File.join(settings.public_folder, 'css', 'theme.css')
      unless File.exist?(theme_css_path)
        theme = V7CMS::Theme.instance rescue nil
        V7CMS::ThemeGenerator.generate_and_write(theme) if theme
      end
    end

    # Custom error pages - check /error/ folder for static files
    # Checks for .html, .shtml, and .php extensions (in that order)
    # Only serve custom HTML for non-API routes (preserve JSON responses for API)
    ERROR_PAGE_EXTENSIONS = %w[.html .shtml .php].freeze

    # Path Apache is asked to look up when the app hands a 404 back. It is not an
    # app prefix, not a vanity page path (underscores) and never a file.
    NOT_FOUND_HANDBACK_PATH = '/__v7cms_not_found__'

    # The same for a 401 an API request without a login gets from a browser that
    # asked for a page (see AuthHelper#halt_unauthorized).
    UNAUTHORIZED_HANDBACK_PATH = '/__v7cms_unauthorized__'
    # And for the 403 a login the admin list refuses gets (see
    # AuthHelper#halt_forbidden_login).
    FORBIDDEN_HANDBACK_PATH = '/__v7cms_forbidden__'
    # And for the 400 a path that is not valid UTF-8 gets from a browser.
    BAD_REQUEST_HANDBACK_PATH = '/__v7cms_bad_request__'
    # And for the 500 a request the app fails on gets (see the error 500 block).
    SERVER_ERROR_HANDBACK_PATH = '/__v7cms_server_error__'
    HANDBACK_PATHS = { 404 => NOT_FOUND_HANDBACK_PATH, 401 => UNAUTHORIZED_HANDBACK_PATH,
                       403 => FORBIDDEN_HANDBACK_PATH, 400 => BAD_REQUEST_HANDBACK_PATH,
                       500 => SERVER_ERROR_HANDBACK_PATH, }.freeze
    @htaccess_cache = {}

    class << self
      # Whether the generated .htaccess names the site's own error page for this
      # status (404 or 401) AND has the rewrite rule that answers the hand-back
      # path with that status. A .htaccess from before the rule was added has
      # the error document alone, and a hand-back would end in a 404 page. The
      # file is read once per modification time and status; missing or
      # unreadable means false.
      def site_error_page_wired?(code)
        path = File.join(V7CMS.project_root, '.htaccess')
        mtime = File.mtime(path)
        cached = @htaccess_cache[[path, code]]
        return cached[1] if cached && cached[0] == mtime

        document = %r{^ErrorDocument #{Integer(code)} /error/#{Integer(code)}\.}
        rule = %r{^RewriteRule\s+\^#{Regexp.escape(HANDBACK_PATHS.fetch(Integer(code)).delete_prefix('/'))}/\?\$\s+-\s+\[R=#{Integer(code)}[,\]]}
        lines = File.readlines(path)
        answer = lines.any? { |line| line.match?(document) } && lines.any? { |line| line.match?(rule) }
        @htaccess_cache[[path, code]] = [mtime, answer]
        answer
      rescue SystemCallError, IOError
        false
      end
    end

    # Helper to find custom error page file
    # Checks project root /error/ folder first, then gem's error folder
    def self.find_error_page(code)
      ERROR_PAGE_EXTENSIONS.each do |ext|
        # Use file_resolver to check project root first, then gem
        path = V7CMS.file_resolver.resolve(File.join('error', "#{code}#{ext}"))
        return path if path
      end
      nil
    end

    # Note: 404 errors are handled by the not_found block below (which also handles redirects)

    error 403 do
      # If response is already JSON (from API routes), don't override
      if response.content_type&.include?('application/json')
        body = response.body
        return body.is_a?(Array) ? body.join : body.to_s
      end

      # A route that answers with a page of its own keeps it (a refused login,
      # see AuthHelper#halt_forbidden_login): the site's 403 file is only right
      # when Apache serves it, since read here its includes or PHP would go out
      # unprocessed.
      if env['v7cms.own_error_page']
        own = response.body
        return own.is_a?(Array) ? own.join : own.to_s
      end

      error_file = self.class.find_error_page(403)
      if error_file
        content_type :html
        File.read(error_file)
      else
        "Forbidden"
      end
    end

    error 500 do
      # If response is already JSON (from API routes), don't override
      if response.content_type&.include?('application/json')
        body = response.body
        return body.is_a?(Array) ? body.join : body.to_s
      end

      if hand_back_server_error?
        status 200
        content_type :html
        headers 'Location' => SERVER_ERROR_HANDBACK_PATH, 'Cache-Control' => 'no-store'
        return ''
      end

      # Without the hand-back only a plain .html page can be sent as it is: an
      # .shtml or .php file read here would go out with its includes or its
      # source unprocessed.
      error_file = self.class.find_error_page(500)
      if error_file && File.extname(error_file) == '.html'
        content_type :html
        File.read(error_file)
      else
        content_type :text
        "Internal Server Error"
      end
    end

    # Every condition for handing a 500 back to Apache, which then serves the
    # site's own 500 page (like hand_back_not_found?). An API request keeps its
    # own answer. This runs after a failure, so it must not raise: when anything
    # here fails the answer is the plain 500.
    def hand_back_server_error?
      return false if env['v7cms.static_build']
      return false unless env['SERVER_SOFTWARE'].to_s.include?('Apache')
      return false if api_request?

      self.class.site_error_page_wired?(500)
    rescue StandardError
      false
    end

    # Collect static rebuilds triggered during this request and run them once
    # at the end. Requests made by the builder itself are left alone.
    before { V7CMS::StaticSite.begin_request(fresh: true) unless env['v7cms.static_build'] }
    after  { V7CMS::StaticSite.end_request unless env['v7cms.static_build'] }

    # A path that is not valid UTF-8 names nothing here. Apache decodes
    # percent-encoding before the app sees the path, so /pages/%c0%af arrives
    # as raw bytes; looking those up in the database raised and answered 500.
    # It is refused before any route, redirect lookup or query sees it, and
    # nothing from the request is written back. A path that is valid UTF-8
    # (/forms/caf%c3%a9) arrives the same way, as bytes with no encoding; it is
    # marked as UTF-8 here so that what the routes take from it can be looked
    # up too.
    # A server that does not decode the path (Puma) passes the encoded form,
    # which the routes decode themselves, so that form is checked as well.
    # A browser gets the site's own 400 page when Apache can serve it (see
    # AuthHelper#halt_bad_request).
    before do
      path = request.path_info.dup.force_encoding(Encoding::UTF_8)
      unless path.valid_encoding? && Rack::Utils.unescape_path(path).force_encoding(Encoding::UTF_8).valid_encoding?
        halt_bad_request
      end

      env['PATH_INFO'] = path
    end

    # Every path under /api/ needs an admin login unless it is listed here.
    # Deny by default: a route added later is protected without anyone adding
    # require_login to it (the per-route calls stay as a second lock). Keep this
    # list short; every entry says why it is public.
    PUBLIC_API_ROUTES = [
      { verb: 'GET', path: '/api/auth/me',
        why: 'the public pages\' admin bar and the admin app ask who is logged in; it answers "not logged in" itself' },
      { verb: 'GET', path: '/api/auth/csrf',
        why: 'the login forms need the token before a session exists' },
      { verb: 'POST', path: '/api/auth/logout',
        why: 'clearing the session and the admin marker cookie must work when the session has already expired' },
      { verb: 'GET', path: '/api/posts/:id/comments',
        why: 'public comments on published posts (comments.js)' },
      { verb: 'POST', path: '/api/posts/:id/comments',
        why: 'visitors submit comments on published posts (comments.js); reCAPTCHA and moderation apply' },
    ].each { |entry| entry[:matcher] = Mustermann.new(entry[:path], **mustermann_opts) }.each(&:freeze).freeze

    # Matches the path the router sees (see #routed_path), anchored at both ends,
    # with the same Mustermann type and options Sinatra compiles routes with.
    def self.public_api_route?(verb, path)
      verb = 'GET' if verb.to_s.upcase == 'HEAD'
      PUBLIC_API_ROUTES.any? { |entry| entry[:verb] == verb.to_s.upcase && !entry[:matcher].match(path).nil? }
    rescue StandardError
      false
    end

    # What is under /api, decided by the router's own matcher: a literal
    # character in a Sinatra route also matches its percent-encoded form
    # (/%61pi/settings reaches GET /api/settings), so a plain prefix test on the
    # raw path would let those through. Built the way Sinatra builds routes.
    API_PATTERNS = ['/api', '/api/*'].map { |path| Mustermann.new(path, **mustermann_opts) }.freeze

    # Rounds of percent-decoding the second check makes before it gives up and
    # treats the path as an API path.
    API_DECODE_ROUNDS = 5

    # The path the router matches routes against (Sinatra's process_route).
    def routed_path
      route = request.path_info
      route = '/' if route.empty? && !settings.empty_path_info?
      route = route[0..-2] if !settings.strict_paths? && route != '/' && route.end_with?('/')
      route
    end

    # Whether this request is under /api, by either of two independent checks:
    # the router's matcher, or the path percent-decoded until it stops changing.
    # Over-matching only costs a 401 on a path that was no API route; anything
    # that goes wrong counts as an API request.
    def api_request?
      return true if API_PATTERNS.any? { |pattern| pattern.match(routed_path) }

      path = request.path_info
      API_DECODE_ROUNDS.times do
        return true if path == '/api' || path.start_with?('/api/')

        decoded = Rack::Utils.unescape_path(path)
        return false if decoded == path

        path = decoded
      end
      true
    rescue StandardError
      true
    end

    # Every route the app defines under /api, for any verb, as the patterns the
    # router matches with. Computed on first use, when all routes are defined,
    # and kept: the route table does not change while the app runs. Walks the
    # class and its parents the way Sinatra's dispatch does.
    def self.api_route_matchers
      @api_route_matchers ||= begin
        klass = self
        patterns = []
        while klass.respond_to?(:routes)
          klass.routes.each do |verb, routes|
            next if verb == 'HEAD'

            routes.map(&:first).each do |pattern|
              path = pattern.to_s
              patterns << pattern if path == '/api' || path.start_with?('/api/')
            end
          end
          klass = klass.superclass
        end
        patterns.freeze
      end
    end

    # Splits a path into the part after the leading slash the way the vanity
    # catch-all does, so an encoded spelling names the same page.
    VANITY_PATTERN = Mustermann.new('/*', **mustermann_opts)

    # An old link to a published page whose address starts with api. The page is
    # now served under /pages/, because /api is the admin API. The path must
    # match no API route, so a page can never shadow one; only GET and HEAD.
    def moved_page_for_api_path
      return unless request.get? || request.head?
      return if self.class.api_route_matchers.any? { |pattern| pattern.match(routed_path) }

      splat = VANITY_PATTERN.params(routed_path)&.fetch('splat', nil)&.first
      slug_path = strip_trailing_slash(splat.to_s)
      return if slug_path.empty? || slug_path.include?('.')

      resolve_page(slug_path)
    rescue StandardError => e
      # The redirect is a courtesy. If the lookup fails (the database is
      # locked or down), the request still gets its 401.
      warn "[v7cms] page lookup for an /api path failed: #{e.class}: #{e.message}"
      nil
    end

    # Runs before route matching, so an unknown /api/ path is answered 401 too
    # and the API does not reveal which routes exist. The one exception is an
    # old link to a published page under /api, which goes to its new address
    # (never cached, so a later change of the page is not masked).
    before do
      next unless api_request?
      next if self.class.public_api_route?(request.request_method, routed_path)

      unless logged_in? && current_user.admin?
        page = moved_page_for_api_path
        if page
          headers 'Cache-Control' => 'no-store'
          redirect page.public_path, 301
        end
      end
      require_login
    end

    # Nothing a protected API route says may be stored by a cache, whatever the
    # status. An after filter runs last (also for halts and error pages), so a
    # route that sets its own cache_control cannot leave a protected response
    # cacheable. The public routes keep what they send.
    after do
      next unless api_request?
      next if self.class.public_api_route?(request.request_method, routed_path)

      headers 'Cache-Control' => 'no-store'
    end

    # Handle vanity URL redirects (for non-Apache deployments like Docker/Rack)
    # Apache handles these via .htaccess, but we need Sinatra fallback for Rack/Puma
    before do
      # Skip reserved paths - let them be handled by their respective routes
      return if request.path_info.start_with?('/api', '/auth', '/admin', '/feed', '/health', '/posts', '/pages', '/forms')
      return if request.path_info == '/'
      return if request.path_info.include?('.')  # Skip static files

      # Check for redirect
      redirect_record = find_redirect(request.path_info)
      if redirect_record
        redirect redirect_record.target_path, 301
      end
    end

    # =========================================================================
    # Admin Panel Routes (served from gem's public directory)
    # =========================================================================

    # Serve admin panel HTML - always from gem to ensure it's available
    get '/admin/' do
      admin_html = File.join(V7CMS.gem_root, 'lib', 'v7cms', 'public', 'admin', 'index.html')
      if File.exist?(admin_html)
        content_type 'text/html'
        File.read(admin_html)
      else
        halt 404, 'Admin panel not found'
      end
    end

    # Redirect /admin to /admin/
    get '/admin' do
      redirect '/admin/'
    end

    # Serve admin JS from gem's public directory
    get '/js/admin.js' do
      admin_js = File.join(V7CMS.gem_root, 'lib', 'v7cms', 'public', 'js', 'admin.js')
      if File.exist?(admin_js)
        content_type 'application/javascript'
        File.read(admin_js)
      else
        halt 404, 'Admin JS not found'
      end
    end

    # Serve comments JS from gem's public directory
    get '/js/comments.js' do
      comments_js = File.join(V7CMS.gem_root, 'lib', 'v7cms', 'public', 'js', 'comments.js')
      if File.exist?(comments_js)
        content_type 'application/javascript'
        File.read(comments_js)
      else
        halt 404, 'Comments JS not found'
      end
    end

    # Serve API docs (admins only). The file lives outside the static public
    # directory so the static file middleware can never serve it anonymously.
    get '/api-docs.html' do
      require_login
      api_docs = File.join(V7CMS.gem_root, 'lib', 'v7cms', 'docs', 'api-docs.html')
      if File.exist?(api_docs)
        content_type 'text/html'
        File.read(api_docs)
      else
        halt 404, 'API docs not found'
      end
    end

    # =========================================================================
    # Public Site Routes
    # =========================================================================

    # Homepage - list all published posts
    get '/' do
      @posts = published_list_items(V7CMS::Post.published.recent)
      @title = 'v7cms'
      @canonical_path = '/'
      erb :index
    end

    # The not-found page, built to public/404.built for Apache to show. A static
    # build request answers 200 so the builder accepts it; any other request
    # answers 404 with the same body a missing page gets.
    get '/404.html' do
      return hand_back_not_found if hand_back_not_found?

      status env['v7cms.static_build'] ? 200 : 404
      not_found_page
    end

    # View a single post by slug
    get '/posts/:slug' do
      @post = V7CMS::Post.find_by(slug: params[:slug])

      if @post.nil?
        return not_found_template
      end

      # Check if post has a published version
      published_version = @post.published_version

      if published_version.nil?
        # No published version - 404 for public, preview for admin
        return not_found_template unless logged_in?

        @preview_mode = true
        @record_type = 'post'
        @record_id = @post.id
        @title = @post.title
        @post_content, @embedded_forms = expand_form_shortcodes(@post.content.to_s)
        @post_content = responsive_content(@post_content)
        @description = plain_text_excerpt(@post.content)
      else
        # Serve published version content
        prepare_post_view(published_version)
        @canonical_path = "/posts/#{@post.slug}"
        @record_type = 'post'
        @record_id = @post.id
      end

      @settings = V7CMS::Setting.instance

      # Use post layout from settings, default to 'standard'
      layout_name = @settings.layout_post.presence || 'standard'
      layout_path = "layouts/post/_#{layout_name}"

      # Check if layout template exists in any view path
      layout_exists = settings.views_paths.any? do |path|
        File.exist?(File.join(path, "#{layout_path}.erb"))
      end

      if layout_exists
        erb layout_path.to_sym, layout: :layout
      else
        erb :post, layout: :layout
      end
    end

    # View a page by slug (supports hierarchical paths like /parent/child)
    get '/pages/*' do
      slug_path = strip_trailing_slash(params[:splat].first)
      @page = resolve_page(slug_path)

      # An old /pages/<slug> link to a child page goes to the page's full path.
      # Only a slug that names exactly one published page redirects; the short
      # URL itself is never built or served.
      if @page.nil? && (child = unique_page_with_slug(slug_path))
        redirect "/pages/#{child.full_slug_path}", 301
      end

      if @page.nil?
        return not_found_template
      end

      prepare_page_view(@page)
      @canonical_path = page_canonical_path(@page)
      @record_type = 'page'
      @record_id = @page.id

      # Check if page uses a layout template (blog_grid, blog_list, etc.)
      if @page.uses_layout_template?
        @items = published_list_items(@page.items_for_display)
        @posts = @items  # Backward compatibility until templates are updated
        @settings = V7CMS::Setting.instance  # Required for layout templates
        erb :"layouts/homepage/_#{@page.page_type}", layout: :layout
      else
        erb :page
      end
    end

    # RSS Feed - generate dynamically at /feed/rss
    get '/feed/rss' do
      halt 404 if static_build_without_site_url?
      content_type 'application/rss+xml', charset: 'utf-8'
      base_url = feed_base_url
      V7CMS::FeedGenerator.new(base_url: base_url).generate_rss
    end

    # Atom Feed - generate dynamically at /feed/atom
    get '/feed/atom' do
      halt 404 if static_build_without_site_url?
      content_type 'application/atom+xml', charset: 'utf-8'
      base_url = feed_base_url
      V7CMS::FeedGenerator.new(base_url: base_url).generate_atom
    end

    # Sitemap - generated dynamically at /sitemap.xml once the site URL is set
    # (it needs absolute URLs, and a build has no request to take them from).
    get '/sitemap.xml' do
      # The before filter skips paths with a dot, so a stored redirect for this
      # path is applied here (Apache applies redirects before anything else).
      redirect_record = find_redirect(request.path_info)
      redirect redirect_record.target_path, 301 if redirect_record

      site_url = configured_site_url
      halt 404 if site_url.blank?

      content_type 'application/xml', charset: 'utf-8'
      V7CMS::SitemapGenerator.new(base_url: site_url).generate
    end

    # =========================================================================
    # API Routes
    # =========================================================================

    # API route for backward compatibility
    get '/api' do
      json message: 'v7cms API - Coming soon'
    end

    # Health check endpoint
    get '/health' do
      db_status = begin
        ActiveRecord::Base.connection.active? ? 'connected' : 'disconnected'
      rescue => e
        'error'
      end
      json status: 'ok', database: db_status
    end

    # Version endpoint
    get '/api/version' do
      json version: V7CMS::VERSION
    end

    # API Documentation
    get '/api/docs' do
      redirect '/api-docs.html'
    end

    # The OpenAPI spec. /api/spec is what the docs page loads: the generated
    # Apache .htaccess returns 404 for any *.json path before the app runs, so
    # an extension-less route is the one that works on shared hosting.
    # /api-spec.json is kept for existing callers on Rack/Puma deployments.
    get '/api/spec' do
      require_login
      openapi_spec_json
    end

    get '/api-spec.json' do
      require_login
      openapi_spec_json
    end

    # =========================================================================
    # Authentication Routes (OAuth)
    # =========================================================================

    # OAuth callback (Google, GitHub, etc. all use this)
    get '/auth/:provider/callback' do
      auth = request.env['omniauth.auth']

      # Get admin email whitelist from environment
      admin_emails_raw = ENV['ADMIN_EMAILS']

      # Fail closed: reject if ADMIN_EMAILS not configured
      halt_forbidden_login if admin_emails_raw.nil? || admin_emails_raw.strip.empty?

      # Parse and normalize email list
      admin_emails = admin_emails_raw.split(',').map(&:strip)
      user_email = auth['info']['email']

      # Check if email is in whitelist
      halt_forbidden_login unless admin_emails.include?(user_email)

      # Email is authorized - create/update user with admin=true
      user = V7CMS::User.from_omniauth(auth)

      if user
        # Track last login time
        user.update!(last_login_at: Time.current)

        # Ensure admin flag is set
        user.update!(admin: true) unless user.admin?

        log_in(user)
        redirect '/admin/'
      else
        halt 401, json({ error: 'Authentication failed' })
      end
    end

    # OAuth failure
    get '/auth/failure' do
      halt_login_failed
    end

    # CSRF token for the login forms: the OmniAuth request phase only accepts
    # a POST carrying the session's authenticity token
    get '/api/auth/csrf' do
      # Session-bound: a cached copy from an old session would fail validation
      cache_control :no_store
      json({ token: Rack::Protection::AuthenticityToken.token(session) })
    end

    # Logout
    post '/api/auth/logout' do
      session.clear
      clear_admin_marker
      json({ success: true })
    end

    # Check auth status
    get '/api/auth/me' do
      # The answer depends on the session cookie: never keep it.
      headers 'Cache-Control' => 'no-store'
      if logged_in?
        # Keep the page-side hint in step with the session.
        set_admin_marker
        json({
          logged_in: true,
          user: {
            id: current_user.id,
            email: current_user.email,
            name: current_user.name,
            avatar_url: current_user.avatar_url,
            provider: current_user.provider,
            admin: current_user.admin
          }
        })
      else
        clear_admin_marker
        json({ logged_in: false })
      end
    end

    # =========================================================================
    # Users API Routes
    # =========================================================================

    # GET /api/users - List all users
    get '/api/users' do
      require_login
      users = V7CMS::User.order(created_at: :desc)
      json({ users: users.map { |u| user_json(u) } })
    end

    # PUT /api/users/:id - Update user (admin status)
    put '/api/users/:id' do
      require_ajax_header
      require_login

      user = V7CMS::User.find_by(id: params[:id])
      halt 404, json({ error: 'User not found' }) unless user

      begin
        data = JSON.parse(request.body.read)
      rescue JSON::ParserError
        halt 422, json({ errors: ['Invalid JSON'] })
      end

      # Only allow updating admin field
      if data.key?('admin')
        new_admin_value = data['admin']

        # Safety: Can't revoke own admin access
        if user.id == current_user.id && new_admin_value == false
          halt 400, json({ error: 'Cannot revoke your own admin access' })
        end

        # Safety: Must keep at least one admin
        if new_admin_value == false && V7CMS::User.where(admin: true).one? && user.admin?
          halt 400, json({ error: 'Cannot revoke - at least one admin must remain' })
        end

        user.update!(admin: new_admin_value)
      end

      json({ user: user_json(user) })
    end

    # =========================================================================
    # Posts API Routes
    # =========================================================================

    # GET /api/posts - List posts
    get '/api/posts' do
      # Apply filters
      posts_scope = if logged_in? && params[:include_drafts] == 'true'
        V7CMS::Post.recent
      else
        V7CMS::Post.published.recent
      end

      # Apply slug filter if provided
      posts_scope = posts_scope.where(slug: params[:slug]) if params[:slug]

      # Get pagination params
      page_params = pagination_params

      # Get total before pagination
      total = posts_scope.count

      # Apply pagination
      posts = posts_scope.limit(page_params[:limit]).offset(page_params[:offset])

      # Build response with metadata
      json({
        posts: posts.map { |p| post_json(p) },
        pagination: pagination_metadata(
          total: total,
          limit: page_params[:limit],
          offset: page_params[:offset],
          count: posts.length
        )
      })
    end

    # GET /api/posts/:id - Get a single post by ID or slug
    get '/api/posts/:id' do
      post = V7CMS::Post.find_by(id: params[:id]) || V7CMS::Post.find_by(slug: params[:id])

      if post.nil?
        halt 404, json({ error: 'Post not found' })
      end

      # Only allow viewing unpublished posts if logged in
      if !post.published? && !logged_in?
        halt 404, json({ error: 'Post not found' })
      end

      json({ post: post_json(post) })
    end

    # POST /api/posts - Create a new post
    post '/api/posts' do
      require_ajax_header
      require_login

      begin
        data = JSON.parse(request.body.read)
      rescue JSON::ParserError
        halt 422, json({ errors: ['Invalid JSON'] })
      end

      post = V7CMS::Post.new(
        title: data['title'],
        slug: data['slug'],
        content: data['content'],
        status: data['status'] || 'draft',
        comments_enabled: data.key?('comments_enabled') ? data['comments_enabled'] : true
      )

      if post.save
        if data.key?('tag_ids') && data['tag_ids'].is_a?(Array)
          valid_tags = V7CMS::Tag.where(id: data['tag_ids'])
          # Removing a tag deletes join rows without callbacks, so the list pages are
          # rebuilt only because the post's own save above was reported.
          post.tags = valid_tags
        end
        status 201
        json({ post: post_json(post) })
      else
        halt 422, json({ errors: post.errors.full_messages })
      end
    end

    # PUT /api/posts/:id - Update a post
    put '/api/posts/:id' do
      require_ajax_header
      require_login

      post = V7CMS::Post.find_by(id: params[:id])

      if post.nil?
        halt 404, json({ error: 'Post not found' })
      end

      begin
        data = JSON.parse(request.body.read)
      rescue JSON::ParserError
        halt 422, json({ errors: ['Invalid JSON'] })
      end

      # Update only provided fields
      post.title = data['title'] if data.key?('title')
      post.slug = data['slug'] if data.key?('slug')
      post.content = data['content'] if data.key?('content')
      post.status = data['status'] if data.key?('status')
      post.comments_enabled = data['comments_enabled'] if data.key?('comments_enabled')

      if post.save
        if data.key?('tag_ids') && data['tag_ids'].is_a?(Array)
          valid_tags = V7CMS::Tag.where(id: data['tag_ids'])
          # Removing a tag deletes join rows without callbacks, so the list pages are
          # rebuilt only because the post's own save above was reported.
          post.tags = valid_tags
        end
        json({ post: post_json(post) })
      else
        halt 422, json({ errors: post.errors.full_messages })
      end
    end

    # DELETE /api/posts/:id - Delete a post
    delete '/api/posts/:id' do
      require_ajax_header
      require_login

      post = V7CMS::Post.find_by(id: params[:id])

      if post.nil?
        halt 404, json({ error: 'Post not found' })
      end

      post.destroy
      status 204
    end

    # PUT /api/posts/:id/status - Update post status (draft/ready)
    put '/api/posts/:id/status' do
      require_ajax_header
      require_login

      post = V7CMS::Post.find_by(id: params[:id])
      halt 404, json({ error: 'Post not found' }) unless post

      begin
        data = JSON.parse(request.body.read)
      rescue JSON::ParserError
        halt 422, json({ errors: ['Invalid JSON'] })
      end

      new_status = data['status']
      unless %w[draft ready].include?(new_status)
        halt 422, json({ errors: ['Invalid status. Must be draft or ready.'] })
      end

      if post.update(status: new_status)
        json({ post: post_json(post) })
      else
        halt 422, json({ errors: post.errors.full_messages })
      end
    end

    # POST /api/posts/:id/publish - Publish a post
    post '/api/posts/:id/publish' do
      require_ajax_header
      require_login

      post = V7CMS::Post.find_by(id: params[:id])
      halt 404, json({ error: 'Post not found' }) unless post

      post.publish!
      json({ post: post_json(post) })
    end

    # POST /api/posts/:id/unpublish - Unpublish a post
    post '/api/posts/:id/unpublish' do
      require_ajax_header
      require_login

      post = V7CMS::Post.find_by(id: params[:id])
      halt 404, json({ error: 'Post not found' }) unless post

      post.unpublish!
      json({ post: post_json(post) })
    end

    # =========================================================================
    # Settings API Routes
    # =========================================================================

    # GET /api/settings - Get current settings (no auth required for public display)
    get '/api/settings' do
      settings = V7CMS::Setting.instance
      json({ settings: settings_json(settings) })
    end

    # PUT /api/settings - Update settings (auth required)
    put '/api/settings' do
      require_ajax_header
      require_login

      settings = V7CMS::Setting.instance

      begin
        data = JSON.parse(request.body.read)
      rescue JSON::ParserError
        halt 422, json({ errors: ['Invalid JSON'] })
      end

      if settings.update(data)
        json({ settings: settings_json(settings) })
      else
        halt 422, json({ errors: settings.errors.full_messages })
      end
    end

    # POST /api/settings/reset - Reset to defaults (auth required)
    post '/api/settings/reset' do
      require_ajax_header
      require_login

      settings = V7CMS::Setting.instance
      settings.reset_to_defaults!

      json({ settings: settings_json(settings) })
    end

    # GET /api/settings/layouts - Get available homepage layouts
    get '/api/settings/layouts' do
      layouts = V7CMS::Setting.available_layouts.map do |name|
        {
          name: name,
          label: name.split('_').map(&:capitalize).join(' '),
          builtin: V7CMS::Setting::HOMEPAGE_LAYOUTS.include?(name)
        }
      end
      json({ layouts: layouts })
    end

    # GET /api/settings/post-layouts - List available post layouts
    get '/api/settings/post-layouts' do
      layouts = V7CMS::Setting.available_post_layouts.map do |name|
        {
          name: name,
          label: name.split('_').map(&:capitalize).join(' '),
          builtin: V7CMS::Setting::POST_LAYOUTS.include?(name)
        }
      end
      json({ layouts: layouts })
    end

    # =========================================================================
    # Theme API Routes
    # =========================================================================

    # GET /api/theme - Get current theme (no auth required for public display)
    get '/api/theme' do
      theme = V7CMS::Theme.instance
      json({ theme: theme_json(theme) })
    end

    # PUT /api/theme - Update theme (auth required)
    put '/api/theme' do
      require_ajax_header
      require_login

      theme = V7CMS::Theme.instance

      begin
        data = JSON.parse(request.body.read)
      rescue JSON::ParserError
        halt 422, json({ errors: ['Invalid JSON'] })
      end

      if theme.update(data)
        json({ theme: theme_json(theme) })
      else
        halt 422, json({ errors: theme.errors.full_messages })
      end
    end

    # POST /api/theme/reset - Reset to defaults (auth required)
    post '/api/theme/reset' do
      require_ajax_header
      require_login

      theme = V7CMS::Theme.instance
      theme.reset_to_defaults!

      json({ theme: theme_json(theme) })
    end

    # GET /api/theme/preview - Preview theme with temporary parameters (no auth, public)
    # Renders an actual page with theme params applied for live preview in iframe
    get '/api/theme/preview' do
      # Set flag so generate_theme_css uses query params instead of database
      params[:theme_preview] = true

      # Get the page to preview (default to homepage)
      preview_page = params[:page] || '/'

      # Render the appropriate page based on the path
      case preview_page
      when '/'
        # Homepage
        @posts = published_list_items(V7CMS::Post.published.recent.limit(5))
        @title = 'Theme Preview - Home'
        erb :index
      when %r{^/posts/(.+)$}
        # Single post
        slug = $1
        @post = V7CMS::Post.published.find_by(slug: slug) || V7CMS::Post.published.first
        if @post
          prepare_post_view(@post.published_version)
          @title = "Theme Preview - #{@post.title}"
          erb :post
        else
          @posts = []
          @title = 'Theme Preview - Home'
          erb :index
        end
      when %r{^/pages/(.+)$}
        # Static page
        slug = $1
        @page = V7CMS::Page.published.find_by(slug: slug) || V7CMS::Page.published.first
        if @page
          prepare_page_view(@page)
          @title = "Theme Preview - #{@page.title}"
          erb :page
        else
          @posts = []
          @title = 'Theme Preview - Home'
          erb :index
        end
      else
        # Default to homepage for unknown paths
        @posts = published_list_items(V7CMS::Post.published.recent.limit(5))
        @title = 'Theme Preview - Home'
        erb :index
      end
    end

    # =========================================================================
    # Redirects API Routes
    # =========================================================================

    # GET /api/redirects - List all redirects
    get '/api/redirects' do
      require_ajax_header
      require_login
      json({ redirects: V7CMS::Redirect.order(:short_path).map { |r| redirect_json(r) } })
    end

    # POST /api/redirects - Create redirect
    post '/api/redirects' do
      require_ajax_header
      require_login

      begin
        data = JSON.parse(request.body.read)
      rescue JSON::ParserError
        halt 422, json({ errors: ['Invalid JSON'] })
      end

      redirect = V7CMS::Redirect.new(short_path: data['short_path'], target_path: data['target_path'])

      if redirect.save
        json({ redirect: redirect_json(redirect) })
      else
        halt 422, json({ errors: redirect.errors.full_messages })
      end
    end

    # PUT /api/redirects/:id - Update redirect
    put '/api/redirects/:id' do
      require_ajax_header
      require_login

      redirect = V7CMS::Redirect.find_by(id: params[:id])
      halt 404, json({ error: 'Redirect not found' }) unless redirect

      begin
        data = JSON.parse(request.body.read)
      rescue JSON::ParserError
        halt 422, json({ errors: ['Invalid JSON'] })
      end

      if redirect.update(short_path: data['short_path'], target_path: data['target_path'])
        json({ redirect: redirect_json(redirect) })
      else
        halt 422, json({ errors: redirect.errors.full_messages })
      end
    end

    # DELETE /api/redirects/:id - Delete redirect
    delete '/api/redirects/:id' do
      require_ajax_header
      require_login

      redirect = V7CMS::Redirect.find_by(id: params[:id])
      halt 404, json({ error: 'Redirect not found' }) unless redirect

      redirect.destroy
      json({ success: true })
    end

    # =========================================================================
    # Tags API Routes
    # =========================================================================

    # GET /api/tags - List all tags
    get '/api/tags' do
      tags = V7CMS::Tag.ordered.left_joins(:posts).group(:id).select('tags.*, COUNT(posts.id) AS cached_posts_count')
      json({ tags: tags.map { |t| tag_json(t) } })
    end

    # POST /api/tags - Create a tag
    post '/api/tags' do
      require_ajax_header
      require_login

      begin
        data = JSON.parse(request.body.read)
      rescue JSON::ParserError
        halt 422, json({ errors: ['Invalid JSON'] })
      end

      tag = V7CMS::Tag.new(name: data['name'])

      if tag.save
        status 201
        json({ tag: tag_json(tag) })
      else
        halt 422, json({ errors: tag.errors.full_messages })
      end
    end

    # PUT /api/tags/:id - Rename a tag
    put '/api/tags/:id' do
      require_ajax_header
      require_login

      tag = V7CMS::Tag.find_by(id: params[:id])
      halt 404, json({ error: 'Tag not found' }) unless tag

      begin
        data = JSON.parse(request.body.read)
      rescue JSON::ParserError
        halt 422, json({ errors: ['Invalid JSON'] })
      end

      tag.name = data['name'] if data.key?('name')

      if tag.save
        json({ tag: tag_json(tag) })
      else
        halt 422, json({ errors: tag.errors.full_messages })
      end
    end

    # DELETE /api/tags/:id - Delete a tag
    delete '/api/tags/:id' do
      require_ajax_header
      require_login

      tag = V7CMS::Tag.find_by(id: params[:id])
      halt 404, json({ error: 'Tag not found' }) unless tag

      count = tag.posts.count
      if count > 0
        halt 409, json({ error: "Cannot delete tag with #{count} posts. Remove the tag from all posts first." })
      end

      # Nullify any pages using this tag as content filter
      V7CMS::Page.where(content_filter_tag_id: tag.id).update_all(content_filter_tag_id: nil)

      tag.destroy
      status 204
      body ''
    end

    # =========================================================================
    # Pages API Routes
    # =========================================================================

    # GET /api/pages - List pages
    get '/api/pages' do
      # Apply filters
      pages_scope = if logged_in? && params[:include_drafts] == 'true'
        V7CMS::Page.ordered
      else
        V7CMS::Page.published.ordered
      end

      # Return hierarchical structure when nested=true
      if params[:nested] == 'true'
        top_level_pages = pages_scope.top_level
        return json({
          pages: top_level_pages.map { |page| page_json_nested(page, 0, pages_scope) }
        })
      end

      # Apply top_level filter if requested
      pages_scope = pages_scope.top_level if params[:top_level] == 'true'

      # Support parent filtering
      pages_scope = pages_scope.where(parent_id: params[:parent_id]) if params[:parent_id]

      # Apply slug filter if provided
      pages_scope = pages_scope.where(slug: params[:slug]) if params[:slug]

      # Get pagination params
      page_params = pagination_params

      # Get total before pagination
      total = pages_scope.count

      # Apply pagination
      pages = pages_scope.limit(page_params[:limit]).offset(page_params[:offset])

      # Build response with metadata
      json({
        pages: pages.map { |page| page_json(page) },
        pagination: pagination_metadata(
          total: total,
          limit: page_params[:limit],
          offset: page_params[:offset],
          count: pages.length
        )
      })
    end

    # GET /api/pages/types - Get available page types
    get '/api/pages/types' do
      static_types = V7CMS::Page::STATIC_PAGE_TYPES.map do |name|
        { name: name, label: name.capitalize, category: 'static' }
      end

      layout_types = V7CMS::Page::LAYOUT_PAGE_TYPES.map do |name|
        { name: name, label: name.split('_').map(&:capitalize).join(' '), category: 'layout' }
      end

      json({ types: static_types + layout_types })
    end

    # GET /api/pages/:id - Get a single page by ID or slug
    get '/api/pages/:id' do
      page = V7CMS::Page.find_by(id: params[:id]) || V7CMS::Page.find_by(slug: params[:id])

      if page.nil?
        halt 404, json({ error: 'Page not found' })
      end

      # Only allow viewing unpublished pages if logged in
      if !page.published? && !logged_in?
        halt 404, json({ error: 'Page not found' })
      end

      json({ page: page_json(page, include_relations: true) })
    end

    # POST /api/pages - Create a new page
    post '/api/pages' do
      require_ajax_header
      require_login

      begin
        data = JSON.parse(request.body.read)
      rescue JSON::ParserError
        halt 422, json({ errors: ['Invalid JSON'] })
      end

      if data['content_filter_tag_id'].present? && !V7CMS::Tag.exists?(data['content_filter_tag_id'])
        halt 422, json({ errors: ['Content filter tag not found'] })
      end

      page = V7CMS::Page.new(
        title: data['title'],
        slug: data['slug'],
        content: data['content'],
        status: data['status'] || 'draft',
        parent_id: data['parent_id'],
        position: data['position'] || 0,
        page_type: data['page_type'] || 'standard',
        content_source: data['content_source'] || 'children',
        items_limit: data['items_limit'] || 10,
        hero_image_url: data['hero_image_url'],
        content_filter_tag_id: data['content_filter_tag_id']
      )

      if page.save
        status 201
        json({ page: page_json(page, include_relations: true) })
      else
        halt 422, json({ errors: page.errors.full_messages })
      end
    end

    # PUT /api/pages/:id - Update a page
    put '/api/pages/:id' do
      require_ajax_header
      require_login

      page = V7CMS::Page.find_by(id: params[:id])

      if page.nil?
        halt 404, json({ error: 'Page not found' })
      end

      begin
        data = JSON.parse(request.body.read)
      rescue JSON::ParserError
        halt 422, json({ errors: ['Invalid JSON'] })
      end

      # Update only provided fields
      page.title = data['title'] if data.key?('title')
      page.slug = data['slug'] if data.key?('slug')
      page.content = data['content'] if data.key?('content')
      page.status = data['status'] if data.key?('status')
      page.parent_id = data['parent_id'] if data.key?('parent_id')
      page.position = data['position'] if data.key?('position')
      page.page_type = data['page_type'] if data.key?('page_type')
      page.content_source = data['content_source'] if data.key?('content_source')
      page.items_limit = data['items_limit'] if data.key?('items_limit')
      page.hero_image_url = data['hero_image_url'] if data.key?('hero_image_url')
      if data.key?('content_filter_tag_id')
        if data['content_filter_tag_id'].present? && !V7CMS::Tag.exists?(data['content_filter_tag_id'])
          halt 422, json({ errors: ['Content filter tag not found'] })
        end
        page.content_filter_tag_id = data['content_filter_tag_id']
      end

      if page.save
        json({ page: page_json(page, include_relations: true) })
      else
        halt 422, json({ errors: page.errors.full_messages })
      end
    end

    # DELETE /api/pages/:id - Delete a page
    delete '/api/pages/:id' do
      require_ajax_header
      require_login

      page = V7CMS::Page.find_by(id: params[:id])

      if page.nil?
        halt 404, json({ error: 'Page not found' })
      end

      page.destroy
      status 204
    end

    # PUT /api/pages/:id/status - Update page status
    put '/api/pages/:id/status' do
      require_ajax_header
      require_login

      page = V7CMS::Page.find_by(id: params[:id])
      halt 404, json({ error: 'Page not found' }) unless page

      begin
        data = JSON.parse(request.body.read)
      rescue JSON::ParserError
        halt 422, json({ errors: ['Invalid JSON'] })
      end

      new_status = data['status']
      unless V7CMS::Page::STATUSES.include?(new_status)
        halt 422, json({ errors: ["Invalid status. Must be one of: #{V7CMS::Page::STATUSES.join(', ')}"] })
      end

      if page.update(status: new_status)
        json({ page: page_json(page, include_relations: true) })
      else
        halt 422, json({ errors: page.errors.full_messages })
      end
    end

    # POST /api/pages/:id/publish - Publish a page
    post '/api/pages/:id/publish' do
      require_ajax_header
      require_login

      page = V7CMS::Page.find_by(id: params[:id])
      halt 404, json({ error: 'Page not found' }) unless page

      page.publish!
      json({ page: page_json(page, include_relations: true) })
    end

    # POST /api/pages/:id/unpublish - Unpublish a page
    post '/api/pages/:id/unpublish' do
      require_ajax_header
      require_login

      page = V7CMS::Page.find_by(id: params[:id])
      halt 404, json({ error: 'Page not found' }) unless page

      page.unpublish!
      json({ page: page_json(page, include_relations: true) })
    end

    # =========================================================================
    # Version History API Routes
    # =========================================================================

    # GET /api/posts/:id/versions - List versions for a post
    get '/api/posts/:id/versions' do
      require_login

      post = V7CMS::Post.find_by(id: params[:id])
      halt 404, json({ error: 'Post not found' }) unless post

      versions = if params[:all] == 'true'
        post.content_versions
      else
        post.content_versions.permanent
      end

      json({
        versions: versions.map { |v| version_json(v) }
      })
    end

    # GET /api/pages/:id/versions - List versions for a page
    get '/api/pages/:id/versions' do
      require_login

      page = V7CMS::Page.find_by(id: params[:id])
      halt 404, json({ error: 'Page not found' }) unless page

      versions = if params[:all] == 'true'
        page.content_versions
      else
        page.content_versions.permanent
      end

      json({
        versions: versions.map { |v| version_json(v) }
      })
    end

    # GET /api/posts/:id/versions/:num - Get specific version with content
    get '/api/posts/:id/versions/:num' do
      require_login

      post = V7CMS::Post.find_by(id: params[:id])
      halt 404, json({ error: 'Post not found' }) unless post

      version = post.version_at(params[:num].to_i)
      halt 404, json({ error: 'Version not found' }) unless version

      json({ version: version_json(version, include_content: true) })
    end

    # GET /api/pages/:id/versions/:num - Get specific version with content
    get '/api/pages/:id/versions/:num' do
      require_login

      page = V7CMS::Page.find_by(id: params[:id])
      halt 404, json({ error: 'Page not found' }) unless page

      version = page.version_at(params[:num].to_i)
      halt 404, json({ error: 'Version not found' }) unless version

      json({ version: version_json(version, include_content: true) })
    end

    # POST /api/posts/:id/versions/:num/restore - Restore post to version
    post '/api/posts/:id/versions/:num/restore' do
      require_ajax_header
      require_login

      post_record = V7CMS::Post.find_by(id: params[:id])
      halt 404, json({ error: 'Post not found' }) unless post_record

      begin
        post_record.restore_version!(params[:num].to_i)
        post_record.reload
        json({ post: post_json(post_record) })
      rescue ActiveRecord::RecordNotFound => e
        halt 404, json({ error: e.message })
      end
    end

    # POST /api/pages/:id/versions/:num/restore - Restore page to version
    post '/api/pages/:id/versions/:num/restore' do
      require_ajax_header
      require_login

      page = V7CMS::Page.find_by(id: params[:id])
      halt 404, json({ error: 'Page not found' }) unless page

      begin
        page.restore_version!(params[:num].to_i)
        page.reload
        json({ page: page_json(page) })
      rescue ActiveRecord::RecordNotFound => e
        halt 404, json({ error: e.message })
      end
    end

    # POST /api/posts/:id/versions/:num/keep - Mark version as permanent
    post '/api/posts/:id/versions/:num/keep' do
      require_ajax_header
      require_login

      post_record = V7CMS::Post.find_by(id: params[:id])
      halt 404, json({ error: 'Post not found' }) unless post_record

      version = post_record.version_at(params[:num].to_i)
      halt 404, json({ error: 'Version not found' }) unless version

      version.mark_permanent!
      json({ version: version_json(version) })
    end

    # POST /api/pages/:id/versions/:num/keep - Mark version as permanent
    post '/api/pages/:id/versions/:num/keep' do
      require_ajax_header
      require_login

      page = V7CMS::Page.find_by(id: params[:id])
      halt 404, json({ error: 'Page not found' }) unless page

      version = page.version_at(params[:num].to_i)
      halt 404, json({ error: 'Version not found' }) unless version

      version.mark_permanent!
      json({ version: version_json(version) })
    end

    # =========================================================================
    # Comments API Routes
    # =========================================================================

    # GET /api/posts/:id/comments - List approved comments for a post (public)
    get '/api/posts/:id/comments' do
      post = find_published_post_or_halt(params[:id])

      limit = [params[:limit].to_i, 1].max
      limit = [limit, 100].min # Cap at 100
      limit = 20 if limit == 0 || params[:limit].nil?

      offset = [params[:offset].to_i, 0].max

      comments = post.comments.approved.order(created_at: :asc).limit(limit).offset(offset)
      total = post.comments.approved.count

      json({
        comments: comments.map { |c| comment_json(c) },
        pagination: {
          total: total,
          limit: limit,
          offset: offset,
          has_more: (offset + limit) < total
        }
      })
    end

    # POST /api/posts/:id/comments - Submit a new comment (public, requires reCAPTCHA)
    post '/api/posts/:id/comments' do
      post_record = find_published_post_or_halt(params[:id])

      # Check if comments are allowed
      halt 403, json({ error: 'Comments are closed for this post' }) unless post_record.comments_allowed?

      data = JSON.parse(request.body.read)
      recaptcha_token = data['recaptcha_token']

      # Verify reCAPTCHA
      recaptcha_score = verify_recaptcha_v3(recaptcha_token, request.ip)

      # Reject if score too low (likely bot)
      if recaptcha_score < 0.5
        halt 400, json({ error: 'reCAPTCHA verification failed. Please try again.' })
      end

      # Create comment
      comment = post_record.comments.build(
        author_name: data['author_name'],
        author_email: data['author_email'],
        author_url: data['author_url'],
        content: data['content'],
        ip_address: request.ip,
        recaptcha_score: recaptcha_score,
        approved: false # Requires moderation
      )

      if comment.save
        json({ success: true, message: 'Comment submitted for moderation. It will appear after approval.' })
      else
        halt 400, json({ error: comment.errors.full_messages.join(', ') })
      end
    end

    # GET /api/comments - List all comments with filters (admin only)
    get '/api/comments' do
      require_login

      status_filter = params[:status] # 'pending', 'approved', 'spam', or nil for all

      comments = case status_filter
      when 'pending'
        V7CMS::Comment.pending
      when 'approved'
        V7CMS::Comment.approved
      when 'spam'
        V7CMS::Comment.spam
      else
        V7CMS::Comment.all
      end

      comments = comments.includes(:post).order(created_at: :desc)

      json({
        comments: comments.map { |c| admin_comment_json(c) }
      })
    end

    # GET /api/comments/pending_count - Get count of pending comments (public for badge)
    get '/api/comments/pending_count' do
      json({ count: V7CMS::Comment.pending_count })
    end

    # PUT /api/comments/:id/approve - Approve a comment (admin only)
    put '/api/comments/:id/approve' do
      require_login

      comment = V7CMS::Comment.find_by(id: params[:id])
      halt 404, json({ error: 'Comment not found' }) unless comment
      comment.update!(approved: true, spam: false)

      json({ success: true, comment: admin_comment_json(comment) })
    end

    # PUT /api/comments/:id/spam - Mark comment as spam (admin only)
    put '/api/comments/:id/spam' do
      require_login

      comment = V7CMS::Comment.find_by(id: params[:id])
      halt 404, json({ error: 'Comment not found' }) unless comment
      comment.update!(spam: true, approved: false)

      json({ success: true, comment: admin_comment_json(comment) })
    end

    # DELETE /api/comments/:id - Delete a comment permanently (admin only)
    delete '/api/comments/:id' do
      require_login

      comment = V7CMS::Comment.find_by(id: params[:id])
      halt 404, json({ error: 'Comment not found' }) unless comment
      comment.destroy

      json({ success: true })
    end

    # ============================================================================
    # Upload File Serving Route
    # ============================================================================

    # GET /upload/* - Serve an existing file under the upload directory
    # (originals and sized copies in development; Apache serves them directly)
    get '/upload/*' do
      path = params[:splat].first.to_s

      # NUL bytes and dot files (the temporary files written while copies are
      # made) are never served.
      halt 404, 'File not found' if path.include?("\0") || File.basename(path).start_with?('.')

      base = File.expand_path(V7CMS::Asset.storage_adapter.base_path)
      # Joined before expanding so a leading "~" is never taken as a home directory.
      halt 404, 'File not found' if path.split('/').any? { |segment| segment.start_with?('~') }

      file_path = File.expand_path(File.join(base, path))
      halt 404, 'File not found' unless file_path.start_with?("#{base}/") && File.file?(file_path)

      # Determine content type
      ext = File.extname(path).downcase
      content_type = case ext
                     when '.jpg', '.jpeg' then 'image/jpeg'
                     when '.png' then 'image/png'
                     when '.gif' then 'image/gif'
                     when '.webp' then 'image/webp'
                     when '.svg' then 'image/svg+xml'
                     when '.pdf' then 'application/pdf'
                     when '.mp3' then 'audio/mpeg'
                     when '.mp4' then 'video/mp4'
                     when '.zip' then 'application/zip'
                     when '.doc' then 'application/msword'
                     when '.docx' then 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
                     when '.xls' then 'application/vnd.ms-excel'
                     when '.xlsx' then 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
                     else 'application/octet-stream'
                     end

      content_type content_type
      send_file file_path
    end

    # =========================================================================
    # Assets API Routes
    # =========================================================================

    # Helper for asset JSON serialization
    def asset_json(asset)
      {
        id: asset.id,
        filename: asset.filename,
        original_filename: asset.original_filename,
        url: asset.url,
        content_type: asset.content_type,
        file_size: asset.file_size,
        width: asset.width,
        height: asset.height,
        alt_text: asset.alt_text,
        type: asset.file_type_category,
        created_at: asset.created_at.iso8601,
        uploaded_by: asset.uploaded_by&.name,
        variants: asset.variants,
        focal_x: (asset.focal_x if V7CMS::Asset.focal_point_columns?),
        focal_y: (asset.focal_y if V7CMS::Asset.focal_point_columns?),
        updated_at: asset.updated_at.iso8601(3)
      }
    end

    # GET /api/assets/capabilities - Check asset system capabilities
    get '/api/assets/capabilities' do
      json({
        image_processing: V7CMS::ImageVariants.available?,
        max_upload_size: V7CMS::Setting.instance.max_upload_size
      })
    end

    # GET /api/assets - List assets with pagination and filtering
    get '/api/assets' do
      page = (params[:page] || 1).to_i
      per_page = [[params[:per_page].to_i, 1].max, 100].min
      per_page = 20 if per_page == 0

      assets = V7CMS::Asset.all

      # Filter by type
      case params[:type]
      when 'image'
        assets = assets.images
      when 'document'
        assets = assets.documents
      when 'audio'
        assets = assets.audio
      when 'video'
        assets = assets.video
      when 'archive'
        assets = assets.archives
      end

      # Search by filename
      if params[:search].present?
        search_term = "%#{params[:search]}%"
        assets = assets.where('filename LIKE ? OR original_filename LIKE ?', search_term, search_term)
      end

      # Sorting
      assets = case params[:sort]
               when 'oldest'
                 assets.order(created_at: :asc)
               when 'filename'
                 assets.order(filename: :asc)
               when 'size'
                 assets.order(file_size: :desc)
               else
                 assets.recent
               end

      total = assets.count
      assets = assets.offset((page - 1) * per_page).limit(per_page)

      json({
        assets: assets.map { |a| asset_json(a) },
        pagination: {
          page: page,
          per_page: per_page,
          total: total,
          pages: (total.to_f / per_page).ceil
        }
      })
    end

    # GET /api/assets/:id - Get single asset
    get '/api/assets/:id' do
      asset = V7CMS::Asset.find_by(id: params[:id])
      halt 404, json({ error: 'Asset not found' }) unless asset

      json(asset_json(asset))
    end

    # POST /api/assets - Upload new asset
    post '/api/assets' do
      require_login

      unless params[:file] && params[:file][:tempfile]
        halt 400, json({ error: 'No file provided' })
      end

      file = params[:file][:tempfile]
      original_filename = params[:file][:filename]
      content_type = params[:file][:type] || 'application/octet-stream'
      file_size = file.size

      # Validate file size
      max_size = V7CMS::Setting.instance.max_upload_size
      if file_size > max_size
        halt 400, json({ error: "File too large. Maximum size is #{max_size / 1_048_576}MB" })
      end

      # Validate content type
      unless V7CMS::Asset::ALLOWED_CONTENT_TYPES.include?(content_type)
        halt 400, json({ error: 'File type not allowed' })
      end

      # Generate unique storage key
      adapter = V7CMS::Asset.storage_adapter
      storage_key = adapter.generate_unique_key(original_filename)

      # Store file
      adapter.store(file, storage_key)

      # Whatever sits at this key under _sized belongs to an earlier file that
      # used it. Remove it whatever this file is, so a copy of a size the new
      # image does not get (or any copy, if none can be made) cannot show the
      # old picture.
      V7CMS::ImageVariants.delete(storage_key)

      # Get image dimensions if applicable
      width, height = nil, nil
      if content_type.start_with?('image/') && !content_type.include?('svg')
        begin
          size = V7CMS::ImageVariants.dimensions(File.join(adapter.base_path, storage_key))
          width, height = size if size
        rescue => e
          warn "Failed to get image dimensions: #{e.message}"
        end
      end

      # Create asset record
      asset = V7CMS::Asset.create!(
        filename: File.basename(storage_key),
        original_filename: original_filename,
        content_type: content_type,
        file_size: file_size,
        storage_key: storage_key,
        width: width,
        height: height,
        uploaded_by: current_user
      )

      if V7CMS::ImageVariants.eligible?(content_type)
        V7CMS::ImageVariants.generate(storage_key, content_type: content_type, focal: asset.focal)
      end

      status 201
      json(asset_json(asset))
    end

    # PUT /api/assets/:id - Update asset metadata
    put '/api/assets/:id' do
      require_login

      asset = V7CMS::Asset.find_by(id: params[:id])
      halt 404, json({ error: 'Asset not found' }) unless asset

      data = JSON.parse(request.body.read) rescue {}
      data = {} unless data.is_a?(Hash)

      # Only alt_text and the focal point can be updated. The focal point is
      # read only when both keys are present; one alone is refused, and
      # nothing is changed.
      focal_given = data.key?('focal_x') && data.key?('focal_y')
      if data.key?('focal_x') != data.key?('focal_y')
        halt 422, json({ error: 'focal_x and focal_y must be sent together' })
      end
      if focal_given && !V7CMS::Asset.focal_point_columns?
        halt 422, json({ error: 'The database needs migrating before focal points can be saved. Run the v7cms migrations (db:migrate) and try again.' })
      end
      focal_given &&= V7CMS::ImageVariants.eligible?(asset.content_type)
      if focal_given
        values = [data['focal_x'], data['focal_y']]
        unless values.all? { |v| v.nil? || (v.is_a?(Numeric) && v.to_f.finite?) }
          halt 422, json({ error: 'focal_x and focal_y must be numbers between 0 and 1, or both null' })
        end

        asset.focal_x, asset.focal_y = values
        focal_changed = asset.focal_x_changed? || asset.focal_y_changed?
        # The two coordinates are always written together. Writing only the
        # one that differs from the loaded row could pair it with a value
        # another request stored meanwhile, leaving one of them null.
        if focal_changed
          asset.focal_x_will_change!
          asset.focal_y_will_change!
        end
      end
      asset.alt_text = data['alt_text'] if data.key?('alt_text')

      unless asset.save
        halt 422, json({ error: asset.errors.full_messages.to_sentence })
      end

      # Remake when the point changed, and also when it was only sent again but
      # the square is missing (an earlier remake may have failed).
      if focal_given && (focal_changed ||
                         !V7CMS::ImageVariants.existing(asset.storage_key).key?(V7CMS::ImageVariants::SQUARE.keys.first))
        begin
          V7CMS::ImageVariants.remake_square(asset.storage_key, content_type: asset.content_type, focal: asset.focal)
        rescue => e
          warn "Failed to remake the square copy for asset #{asset.id}: #{e.message}"
        end
      end

      json(asset_json(asset))
    end

    # DELETE /api/assets/:id - Delete asset
    delete '/api/assets/:id' do
      require_login

      asset = V7CMS::Asset.find_by(id: params[:id])
      halt 404, json({ error: 'Asset not found' }) unless asset

      # The original and the copies go together under the key's lock, so a
      # remake or backfill that is converting finds the original gone and
      # publishes nothing. Built pages refer to the width copies in their
      # srcset. Once the copies are gone those URLs are broken, and a smaller
      # image uploaded under the same name would leave them so, so every built
      # page is rebuilt.
      adapter = V7CMS::Asset.storage_adapter
      had_width_copies = false
      V7CMS::ImageVariants.delete(asset.storage_key) do
        had_width_copies = V7CMS::ImageVariants.existing(asset.storage_key).keys.intersect?(V7CMS::ImageVariants::WIDTHS.keys)
        adapter.delete(asset.storage_key)
      end

      # Delete database record
      asset.destroy!
      V7CMS::StaticSite.request_full_rebuild if had_width_copies

      json({ success: true })
    end

    # =========================================================================
    # Menus API Routes
    # =========================================================================

    # Menu serialization helper
    def menu_json(menu, include_items: false)
      result = {
        id: menu.id,
        name: menu.name,
        slug: menu.slug,
        location: menu.location,
        item_count: menu.menu_items_count,
        created_at: menu.created_at&.iso8601
      }
      result[:items] = menu.nested_items if include_items
      result
    end

    # Menu item serialization helper
    def menu_item_json(item)
      {
        id: item.id,
        menu_id: item.menu_id,
        label: item.label,
        link_type: item.link_type,
        linkable_type: item.linkable_type,
        linkable_id: item.linkable_id,
        url: item.url,
        href: item.href,
        target: item.target,
        parent_id: item.parent_id,
        position: item.position,
        css_class: item.css_class
      }
    end

    # GET /api/menus - List all menus
    get '/api/menus' do
      require_login

      menus = V7CMS::Menu.all.order(:name)
      json({ menus: menus.map { |m| menu_json(m) } })
    end

    # GET /api/menus/:id - Get menu by id or slug with nested items
    get '/api/menus/:id' do
      require_login

      menu = V7CMS::Menu.find_by(id: params[:id]) || V7CMS::Menu.by_slug(params[:id])
      halt 404, json({ error: 'Menu not found' }) unless menu

      json({ menu: menu_json(menu, include_items: true) })
    end

    # POST /api/menus - Create menu
    post '/api/menus' do
      require_ajax_header
      require_login

      data = parse_json_body
      menu = V7CMS::Menu.new(
        name: data['name'],
        slug: data['slug'],
        location: data['location']
      )

      if menu.save
        status 201
        json({ menu: menu_json(menu) })
      else
        halt 422, json({ errors: menu.errors.full_messages })
      end
    end

    # PUT /api/menus/:id - Update menu
    put '/api/menus/:id' do
      require_ajax_header
      require_login

      menu = V7CMS::Menu.find_by(id: params[:id])
      halt 404, json({ error: 'Menu not found' }) unless menu

      data = parse_json_body
      updates = {}
      updates[:name] = data['name'] if data.key?('name')
      updates[:slug] = data['slug'] if data.key?('slug')
      updates[:location] = data['location'] if data.key?('location')

      if menu.update(updates)
        json({ menu: menu_json(menu) })
      else
        halt 422, json({ errors: menu.errors.full_messages })
      end
    end

    # DELETE /api/menus/:id - Delete menu
    delete '/api/menus/:id' do
      require_ajax_header
      require_login

      menu = V7CMS::Menu.find_by(id: params[:id])
      halt 404, json({ error: 'Menu not found' }) unless menu

      menu.destroy!
      json({ success: true })
    end

    # POST /api/menus/:id/items - Add item to menu
    post '/api/menus/:id/items' do
      require_ajax_header
      require_login

      menu = V7CMS::Menu.find_by(id: params[:id])
      halt 404, json({ error: 'Menu not found' }) unless menu

      data = parse_json_body
      item = menu.menu_items.build(
        label: data['label'],
        link_type: data['link_type'] || 'custom',
        url: data['url'],
        target: data['target'],
        parent_id: data['parent_id'],
        position: data['position'] || (menu.menu_items.maximum(:position).to_i + 1),
        linkable_type: data['linkable_type'],
        linkable_id: data['linkable_id'],
        css_class: data['css_class']
      )

      if item.save
        status 201
        json({ item: menu_item_json(item) })
      else
        halt 422, json({ errors: item.errors.full_messages })
      end
    end

    # PUT /api/menu-items/:id - Update menu item
    put '/api/menu-items/:id' do
      require_ajax_header
      require_login

      item = V7CMS::MenuItem.find_by(id: params[:id])
      halt 404, json({ error: 'Menu item not found' }) unless item

      data = parse_json_body
      updates = {}
      updates[:label] = data['label'] if data.key?('label')
      updates[:url] = data['url'] if data.key?('url')
      updates[:target] = data['target'] if data.key?('target')
      updates[:parent_id] = data['parent_id'] if data.key?('parent_id')
      updates[:position] = data['position'] if data.key?('position')
      updates[:link_type] = data['link_type'] if data.key?('link_type')
      updates[:linkable_type] = data['linkable_type'] if data.key?('linkable_type')
      updates[:linkable_id] = data['linkable_id'] if data.key?('linkable_id')
      updates[:css_class] = data['css_class'] if data.key?('css_class')

      if item.update(updates)
        json({ item: menu_item_json(item) })
      else
        halt 422, json({ errors: item.errors.full_messages })
      end
    end

    # DELETE /api/menu-items/:id - Delete menu item
    delete '/api/menu-items/:id' do
      require_ajax_header
      require_login

      item = V7CMS::MenuItem.find_by(id: params[:id])
      halt 404, json({ error: 'Menu item not found' }) unless item

      item.destroy!
      json({ success: true })
    end

    # PUT /api/menus/:id/reorder - Reorder menu items
    put '/api/menus/:id/reorder' do
      require_ajax_header
      require_login

      menu = V7CMS::Menu.find_by(id: params[:id])
      halt 404, json({ error: 'Menu not found' }) unless menu

      data = parse_json_body
      items = data['items'] || []

      begin
        ActiveRecord::Base.transaction do
          items.each do |item_data|
            item = menu.menu_items.find_by(id: item_data['id'])
            next unless item

            item.update!(position: item_data['position'], parent_id: item_data['parent_id'])
          end
        end
      rescue ActiveRecord::RecordInvalid => e
        halt 422, json({ errors: [e.message] })
      end

      json({ success: true, menu: menu_json(menu, include_items: true) })
    end

    # =========================================================================
    # Form Builder API Routes
    # =========================================================================

    # Form serialization helper
    def form_json(form, include_fields: false)
      result = {
        id: form.id,
        name: form.name,
        slug: form.slug,
        description: form.description,
        submit_button_text: form.submit_button_text,
        success_message: form.success_message,
        notification_email: form.notification_email,
        store_submissions: form.store_submissions,
        send_notifications: form.send_notifications,
        require_recaptcha: form.require_recaptcha,
        recaptcha_threshold: form.recaptcha_threshold,
        spam_behavior: form.spam_behavior,
        published: form.published,
        fields_count: form.form_fields.size,
        submissions_count: form.respond_to?(:submissions_count_cache) ? form.submissions_count_cache : form.form_submissions.count,
        created_at: form.created_at&.iso8601,
        updated_at: form.updated_at&.iso8601
      }
      if include_fields
        result[:fields] = form.form_fields.map { |f| form_field_json(f) }
      end
      result
    end

    # Form field serialization helper
    def form_field_json(field)
      {
        id: field.id,
        form_id: field.form_id,
        field_type: field.field_type,
        name: field.name,
        label: field.label,
        placeholder: field.placeholder,
        help_text: field.help_text,
        required: field.required,
        options: field.options,
        validation_rules: field.validation_rules,
        position: field.position
      }
    end

    # Submission serialization helper
    def submission_json(submission)
      {
        id: submission.id,
        form_id: submission.form_id,
        data: submission.parsed_data,
        ip_address: submission.ip_address,
        recaptcha_score: submission.recaptcha_score,
        spam: submission.spam,
        created_at: submission.created_at&.iso8601
      }
    end

    def sanitize_csv_value(value)
      str = value.to_s
      str.lstrip.match?(/\A[=+\-@\t\r]/) ? "'#{str}" : str
    end

    # GET /api/forms - List all forms
    get '/api/forms' do
      require_login

      forms = V7CMS::Form
              .includes(:form_fields)
              .left_joins(:form_submissions)
              .select('forms.*, COUNT(form_submissions.id) AS submissions_count_cache')
              .group('forms.id')
              .order(created_at: :desc)
      json({ forms: forms.map { |f| form_json(f) } })
    end

    # POST /api/forms - Create form
    post '/api/forms' do
      require_ajax_header
      require_login

      data = parse_json_body
      form = V7CMS::Form.new(
        name: data['name'],
        slug: data['slug'].to_s.strip.empty? ? nil : data['slug'],
        description: data['description'],
        submit_button_text: data['submit_button_text'] || 'Submit',
        success_message: data['success_message'] || 'Thank you for your submission.',
        notification_email: data['notification_email'],
        store_submissions: data.fetch('store_submissions', true),
        send_notifications: data.fetch('send_notifications', false),
        require_recaptcha: data.fetch('require_recaptcha', true),
        recaptcha_threshold: data.fetch('recaptcha_threshold', 0.5),
        spam_behavior: data.fetch('spam_behavior', 'store'),
        published: data.fetch('published', false)
      )

      if form.save
        status 201
        json({ form: form_json(form, include_fields: true) })
      else
        halt 422, json({ errors: form.errors.full_messages })
      end
    end

    # GET /api/forms/:id - Get form with fields
    get '/api/forms/:id' do
      require_login

      form = V7CMS::Form.includes(:form_fields).find_by(id: params[:id])
      halt 404, json({ error: 'Form not found' }) unless form

      json({ form: form_json(form, include_fields: true) })
    end

    # PUT /api/forms/:id - Update form
    put '/api/forms/:id' do
      require_ajax_header
      require_login

      form = V7CMS::Form.find_by(id: params[:id])
      halt 404, json({ error: 'Form not found' }) unless form

      data = parse_json_body
      attrs = {}
      %w[name slug description submit_button_text success_message notification_email spam_behavior].each do |key|
        attrs[key.to_sym] = data[key] if data.key?(key)
      end
      %w[store_submissions send_notifications require_recaptcha published].each do |key|
        attrs[key.to_sym] = data[key] if data.key?(key)
      end
      attrs[:recaptcha_threshold] = data['recaptcha_threshold'] if data.key?('recaptcha_threshold')

      if form.update(attrs)
        json({ form: form_json(form, include_fields: true) })
      else
        halt 422, json({ errors: form.errors.full_messages })
      end
    end

    # DELETE /api/forms/:id - Delete form
    delete '/api/forms/:id' do
      require_ajax_header
      require_login

      form = V7CMS::Form.find_by(id: params[:id])
      halt 404, json({ error: 'Form not found' }) unless form

      form.destroy
      json({ success: true })
    end

    # POST /api/forms/:id/fields - Add field to form
    post '/api/forms/:id/fields' do
      require_ajax_header
      require_login

      form = V7CMS::Form.find_by(id: params[:id])
      halt 404, json({ error: 'Form not found' }) unless form

      data = parse_json_body
      field = form.form_fields.build(
        field_type: data['field_type'],
        name: data['name'].to_s.strip.empty? ? nil : data['name'],
        label: data['label'],
        placeholder: data['placeholder'],
        help_text: data['help_text'],
        required: data.fetch('required', false),
        options: data['options'].is_a?(String) ? data['options'] : data['options']&.to_json,
        validation_rules: data['validation_rules'].is_a?(String) ? data['validation_rules'] : data['validation_rules']&.to_json,
        position: data['position'] || form.form_fields.count
      )

      if field.save
        status 201
        json({ field: form_field_json(field) })
      else
        halt 422, json({ errors: field.errors.full_messages })
      end
    end

    # PUT /api/form-fields/:id - Update form field
    put '/api/form-fields/:id' do
      require_ajax_header
      require_login

      field = V7CMS::FormField.find_by(id: params[:id])
      halt 404, json({ error: 'Field not found' }) unless field

      data = parse_json_body
      attrs = {}
      %w[field_type name label placeholder help_text].each do |key|
        attrs[key.to_sym] = data[key] if data.key?(key)
      end
      attrs[:required] = data['required'] if data.key?('required')
      attrs[:position] = data['position'] if data.key?('position')
      if data.key?('options')
        attrs[:options] = data['options'].is_a?(String) ? data['options'] : data['options']&.to_json
      end
      if data.key?('validation_rules')
        attrs[:validation_rules] = data['validation_rules'].is_a?(String) ? data['validation_rules'] : data['validation_rules']&.to_json
      end

      if field.update(attrs)
        json({ field: form_field_json(field) })
      else
        halt 422, json({ errors: field.errors.full_messages })
      end
    end

    # DELETE /api/form-fields/:id - Delete form field
    delete '/api/form-fields/:id' do
      require_ajax_header
      require_login

      field = V7CMS::FormField.find_by(id: params[:id])
      halt 404, json({ error: 'Field not found' }) unless field

      field.destroy
      json({ success: true })
    end

    # PUT /api/forms/:id/reorder-fields - Reorder form fields
    put '/api/forms/:id/reorder-fields' do
      require_ajax_header
      require_login

      form = V7CMS::Form.find_by(id: params[:id])
      halt 404, json({ error: 'Form not found' }) unless form

      data = parse_json_body
      field_ids = data['field_ids'] || []
      field_ids.each_with_index do |field_id, index|
        V7CMS::FormField.where(id: field_id, form_id: form.id).update_all(position: index)
      end
      V7CMS::StaticSite.changed(form)

      json({ success: true })
    end

    # =========================================================================
    # Form Submission Routes
    # =========================================================================

    # GET /api/forms/:id/submissions - List submissions for a form
    get '/api/forms/:id/submissions' do
      require_login

      form = V7CMS::Form.find_by(id: params[:id])
      halt 404, json({ error: 'Form not found' }) unless form

      scope = form.form_submissions.order(created_at: :desc)
      scope = scope.not_spam if params[:filter] == 'not_spam'
      scope = scope.spam if params[:filter] == 'spam'

      page = (params[:page] || 1).to_i
      per_page = [[(params[:per_page] || 25).to_i, 1].max, 100].min
      total = scope.count
      submissions = scope.offset((page - 1) * per_page).limit(per_page)

      json({ submissions: submissions.map { |s| submission_json(s) }, total: total, page: page, per_page: per_page })
    end

    # GET /api/forms/:id/submissions/export - CSV export (MUST be before :submission_id route)
    get '/api/forms/:id/submissions/export' do
      require_login

      form = V7CMS::Form.includes(:form_fields).find_by(id: params[:id])
      halt 404, json({ error: 'Form not found' }) unless form

      require 'csv'
      require 'date'
      fields = form.form_fields.to_a
      submissions = form.form_submissions

      csv_string = CSV.generate do |csv|
        headers = ['Submission ID'] + fields.map { |f| f.label || f.name } + ['IP Address', 'reCAPTCHA Score', 'Spam', 'Submitted At']
        csv << headers
        submissions.find_each do |sub|
          data = sub.parsed_data
          row = [sub.id]
          fields.each do |field|
            value = data[field.name]
            value = (value == 'true' ? 'Yes' : 'No') if field.field_type == 'checkbox'
            row << sanitize_csv_value(value || '')
          end
          row += [sub.ip_address, sub.recaptcha_score, sub.spam ? 'Yes' : 'No', sub.created_at&.iso8601]
          csv << row
        end
      end

      content_type 'text/csv'
      attachment "#{form.slug}-submissions-#{Date.today.iso8601}.csv"
      csv_string
    end

    # GET /api/forms/:id/submissions/:submission_id - Get single submission
    get '/api/forms/:id/submissions/:submission_id' do
      require_login

      form = V7CMS::Form.find_by(id: params[:id])
      halt 404, json({ error: 'Form not found' }) unless form

      submission = form.form_submissions.find_by(id: params[:submission_id])
      halt 404, json({ error: 'Submission not found' }) unless submission

      json({ submission: submission_json(submission) })
    end

    # DELETE /api/forms/:id/submissions/:submission_id - Delete submission
    delete '/api/forms/:id/submissions/:submission_id' do
      require_ajax_header
      require_login

      form = V7CMS::Form.find_by(id: params[:id])
      halt 404, json({ error: 'Form not found' }) unless form

      submission = form.form_submissions.find_by(id: params[:submission_id])
      halt 404, json({ error: 'Submission not found' }) unless submission

      submission.destroy
      json({ success: true })
    end

    # =========================================================================
    # Public Form Routes
    # =========================================================================

    # GET /forms/:slug - Display public form
    get '/forms/:slug' do
      @form = V7CMS::Form.published.includes(:form_fields).find_by(slug: params[:slug])
      halt 404 unless @form

      @form_html = V7CMS::FormRenderer.render(@form)
      @settings = V7CMS::Setting.instance
      erb :form, layout: :layout
    end

    # POST /forms/:slug/submit - Submit form data
    post '/forms/:slug/submit' do
      form = V7CMS::Form.published.includes(:form_fields).find_by(slug: params[:slug])
      halt 404, json({ error: 'Form not found' }) unless form

      data = JSON.parse(request.body.read) rescue halt(422, json({ errors: ['Invalid JSON'] }))
      halt 422, json({ errors: ['Invalid submission data'] }) unless data.is_a?(Hash)

      recaptcha_token = data.delete('recaptcha_token')

      errors = form.validate_submission(data)
      halt 422, json({ errors: errors }) unless errors.empty?

      is_spam = false
      recaptcha_score = nil

      if form.require_recaptcha
        recaptcha_score = verify_recaptcha_v3(recaptcha_token, request.ip, action: 'form_submit')
        if recaptcha_score < form.recaptcha_threshold
          is_spam = true
          if form.spam_behavior == 'reject'
            halt 422, json({ success: false, errors: ['Your submission could not be processed. Please try again.'] })
          end
        end
      end

      submission = nil
      if form.store_submissions
        submission = form.form_submissions.create!(
          data: data.to_json,
          ip_address: request.ip,
          recaptcha_score: recaptcha_score,
          spam: is_spam
        )
      end

      unless is_spam
        V7CMS::FormMailer.send_notification(form, data, submission)
      end

      json({ success: true, message: form.success_message })
    end

    # Vanity page routes - serves published pages at their full_slug_path
    # This catch-all is at the bottom of the route stack so all other routes
    # (posts, API, admin, forms, etc.) take priority via Sinatra's top-down matching.
    get '/*' do
      slug_path = strip_trailing_slash(params[:splat].first)

      # Skip paths that look like file requests (have extensions)
      pass if slug_path.include?('.')

      @page = resolve_page(slug_path)
      pass unless @page

      prepare_page_view(@page)
      @canonical_path = page_canonical_path(@page)
      @record_type = 'page'
      @record_id = @page.id

      if @page.uses_layout_template?
        @items = published_list_items(@page.items_for_display)
        @posts = @items
        @settings = V7CMS::Setting.instance
        erb :"layouts/homepage/_#{@page.page_type}", layout: :layout
      else
        erb :page
      end
    end

    # =========================================================================
    # Redirect Handler (for Docker/Rack deployments without Apache .htaccess)
    # =========================================================================
    # This catch-all route checks for custom redirects stored in the database.
    # For Apache/FastCGI deployments, redirects are handled via .htaccess rules.
    # For Docker/Rack/Puma deployments, this Sinatra handler provides the same
    # functionality by checking the Redirect model before returning a 404.
    # =========================================================================
    not_found do
      # Only check for redirects if we have a path to check
      request_path = request.path_info

      # Look for a matching redirect in the database
      redirect_record = find_redirect(request_path)

      if redirect_record
        # Perform 301 redirect to target path
        redirect redirect_record.target_path, 301
      elsif body.nil? || body.empty? || (body.is_a?(Array) && body.first.to_s.empty?)
        # Only set default 404 response if the route didn't already set a body
        # (This preserves custom 404 responses from halt 404, json(...))
        if api_request?
          content_type :json
          { error: 'Not found' }.to_json
        else
          return hand_back_not_found if hand_back_not_found?

          not_found_page
        end
      end
      # If body was already set by the route, just return it as-is
    end

    # =========================================================================
    # Helper Methods
    # =========================================================================

    # Every condition for answering an HTML 404 by handing it to Apache, so no
    # route can forget one. See hand_back_not_found.
    def hand_back_not_found?
      return false if api_request?
      return false if response.content_type.to_s.include?('json')
      return false if env['v7cms.static_build']
      return false unless env['SERVER_SOFTWARE'].to_s.include?('Apache')
      return false if request.path_info == NOT_FOUND_HANDBACK_PATH

      self.class.site_error_page_wired?(404)
    end

    # A 200 with a local Location makes Apache restart the request at that path,
    # which does not exist, so Apache answers 404 with the site's own error page.
    def hand_back_not_found
      status 200
      content_type :html
      headers 'Location' => NOT_FOUND_HANDBACK_PATH
      ''
    end

    # The themed 404 template, or the hand-back when Apache can serve the site's page.
    def not_found_template
      return hand_back_not_found if hand_back_not_found?

      status 404
      @title = '404 - Page Not Found'
      erb :'404'
    end

    # The body of the not-found page: a custom error page file (.html, .shtml,
    # .php) if the project has one, else the 404 template in the layout. It
    # depends only on the site's content and settings, never on the request, so
    # the builder can write it to public/404.html.
    def not_found_page
      content_type :html
      error_file = self.class.find_error_page(404)
      return File.read(error_file) if error_file

      @settings = V7CMS::Setting.instance
      @title = '404 - Page Not Found'
      erb :'404'
    end

    # /404.html is answered by its route, never by a file in the public folder:
    # the builder's own request must render the page afresh, not copy a
    # public/404.html the site keeps for itself.
    #
    # Nor is a file ever served for an API request: Sinatra looks for a file
    # before any `before` filter, so a public/api/posts would answer /api/posts
    # without the login the filter asks for. The request goes on to the filter
    # and the routes.
    def static!(*)
      return if request.path_info == '/404.html'
      return if api_request?

      super
    end

    def openapi_spec_json
      docs_path = File.join(V7CMS.gem_root, 'app', 'docs', 'api_docs.rb')
      require docs_path if File.exist?(docs_path)
      content_type :json
      ApiDocs.generate_spec.to_json
    end

    # JSON helper
    def json(data)
      content_type :json
      data.to_json
    end

    # Parse JSON request body, halt 422 on malformed input
    def parse_json_body
      JSON.parse(request.body.read)
    rescue JSON::ParserError
      halt 422, json({ errors: ['Invalid JSON'] })
    end

    # Post serialization helper
    def post_json(post)
      {
        id: post.id,
        title: post.title,
        slug: post.slug,
        content: post.content,
        published: post.published?,
        status: post.status,
        published_version_id: post.published_version_id,
        has_unpublished_changes: post.has_unpublished_changes?,
        created_at: post.created_at,
        updated_at: post.updated_at,
        comments_enabled: post.comments_enabled,
        comments_allowed: post.comments_allowed?,
        tags: post.tags.map { |t| { id: t.id, name: t.name, slug: t.slug } }
      }
    end

    # Tag serialization helper
    def tag_json(tag)
      {
        id: tag.id,
        name: tag.name,
        slug: tag.slug,
        posts_count: tag.respond_to?(:cached_posts_count) ? tag.cached_posts_count : tag.posts.count
      }
    end

    # The stored site URL when there is one (a build has no request, so the
    # built feeds and the dynamic ones must agree), else the request's host.
    def feed_base_url
      site_url = configured_site_url
      site_url.presence || "#{request.scheme}://#{request.host_with_port}"
    end

    # The Site URL, read fresh from the database (not the per-process cached
    # Setting) once per request, so every worker agrees after a change.
    def configured_site_url
      @configured_site_url ||= V7CMS::Setting.configured_site_url
    end

    # A static build has no request host of its own (the builder's is a mock),
    # so with a blank Site URL the feeds have no address to use and nothing
    # may be written. A real request keeps the request-host fallback.
    def static_build_without_site_url?
      env['v7cms.static_build'] && configured_site_url.blank?
    end

    # Settings serialization helper
    def settings_json(setting)
      {
        site_title: setting.site_title,
        site_tagline: setting.site_tagline,
        site_author: setting.site_author,
        site_url: setting.site_url,
        welcome_title: setting.welcome_title,
        welcome_subtitle: setting.welcome_subtitle,
        footer_text: setting.footer_text,
        show_copyright_year: setting.show_copyright_year,
        meta_description: setting.meta_description,
        meta_keywords: setting.meta_keywords,
        contact_email: setting.contact_email,
        github_url: setting.github_url,
        social_url: setting.social_url,
        posts_per_page: setting.posts_per_page,
        date_format: setting.date_format,
        allow_comments: setting.allow_comments,
        reserved_redirect_paths: setting.reserved_redirect_paths,
        layout_homepage: setting.layout_homepage,
        layout_post: setting.layout_post
      }
    end

    # User serialization helper
    def user_json(user)
      {
        id: user.id,
        email: user.email,
        name: user.name,
        provider: user.provider,
        avatar_url: user.avatar_url,
        admin: user.admin,
        created_at: user.created_at,
        last_login_at: user.last_login_at
      }
    end

    # Redirect serialization helper
    def redirect_json(redirect)
      {
        id: redirect.id,
        short_path: redirect.short_path,
        target_path: redirect.target_path,
        created_at: redirect.created_at,
        updated_at: redirect.updated_at
      }
    end

    # Theme serialization helper
    def theme_json(theme)
      # Load theme config
      theme_config_path = File.join(V7CMS.gem_root, 'config', 'theme_fields.rb')
      require theme_config_path if File.exist?(theme_config_path)

      # Build hash from all fields defined in ThemeConfig
      result = { id: theme.id }

      ThemeConfig.field_names.each do |field|
        result[field] = theme.send(field) if theme.respond_to?(field)
      end

      result
    end

    # Page serialization helper
    def page_json(page, include_relations: false)
      result = {
        id: page.id,
        title: page.title,
        slug: page.slug,
        content: page.content,
        published: page.published?,
        status: page.status,
        published_version_id: page.published_version_id,
        has_unpublished_changes: page.has_unpublished_changes?,
        parent_id: page.parent_id,
        position: page.position,
        page_type: page.page_type,
        content_source: page.content_source,
        items_limit: page.items_limit,
        hero_image_url: page.hero_image_url,
        content_filter_tag_id: page.content_filter_tag_id,
        content_filter_tag: page.content_filter_tag ? { id: page.content_filter_tag.id, name: page.content_filter_tag.name, slug: page.content_filter_tag.slug } : nil,
        created_at: page.created_at,
        updated_at: page.updated_at
      }

      if include_relations
        result[:depth] = page.depth
        result[:has_children] = page.has_children?
        result[:parent] = page.parent ? { id: page.parent.id, title: page.parent.title, slug: page.parent.slug } : nil
        result[:children] = page.children.ordered.map { |c| { id: c.id, title: c.title, slug: c.slug, published: c.published? } }
        result[:breadcrumb_trail] = page.breadcrumb_trail.map { |p| { id: p.id, title: p.title, slug: p.slug } }
      end

      result
    end

    # Nested page serialization helper for hierarchical tree view
    def page_json_nested(page, depth, scope)
      base = page_json(page)
      base[:depth] = depth
      base[:children] = page.children.merge(scope).map { |c| page_json_nested(c, depth + 1, scope) }
      base
    end

    # Comment serialization helper
    # Only published posts have public comments (the list and the form), as
    # /posts/:slug answers 404 for drafts.
    def find_published_post_or_halt(id)
      post = V7CMS::Post.find_by(id: id)
      halt 404, json({ error: 'Post not found' }) unless post&.published_version
      post
    end

    # Rows saved before the author_url check was anchored may hold a value
    # that is not an http(s) address; never hand such a value to a page.
    def safe_author_url(url)
      url.to_s.match?(V7CMS::Comment::AUTHOR_URL_FORMAT) ? url : nil
    end

    def comment_json(comment)
      {
        id: comment.id,
        author_name: comment.author_name,
        author_url: safe_author_url(comment.author_url),
        content: comment.content,
        created_at: comment.created_at.iso8601,
        post_id: comment.post_id
      }
    end

    # Admin comment serialization helper (includes sensitive fields)
    def admin_comment_json(comment)
      {
        id: comment.id,
        author_name: comment.author_name,
        author_email: comment.author_email,
        author_url: safe_author_url(comment.author_url),
        content: comment.content,
        ip_address: comment.ip_address,
        recaptcha_score: comment.recaptcha_score,
        approved: comment.approved,
        spam: comment.spam,
        created_at: comment.created_at.iso8601,
        post: {
          id: comment.post.id,
          title: comment.post.title,
          slug: comment.post.slug
        }
      }
    end

    # Version serialization helper
    def version_json(version, include_content: false)
      result = {
        version_number: version.version_number,
        version_type: version.version_type,
        workflow_state: version.workflow_state,
        title: version.title,
        permanent: version.permanent?,
        expires_at: version.expires_at&.iso8601,
        created_at: version.created_at.iso8601,
        created_by: version.created_by&.name || 'Unknown'
      }
      if include_content
        result[:content] = version.content
        result[:metadata] = version.metadata_hash
      end
      result
    end

    # Logging helper for reCAPTCHA methods - falls back to $stderr when logger is unavailable
    def recaptcha_log(level, message)
      if respond_to?(:logger) && (log = begin; logger; rescue; nil; end)
        log.send(level, message)
      else
        warn "[#{level}] #{message}"
      end
    end

    # reCAPTCHA verification helper - supports both Enterprise and Standard v3
    def verify_recaptcha_v3(token, remote_ip, action: 'submit_comment')
      return 1.0 if ENV['RACK_ENV'] == 'test' # Bypass in tests

      # Skip verification when reCAPTCHA is not configured
      unless (ENV['RECAPTCHA_PROJECT_ID'] && ENV['RECAPTCHA_API_KEY']) || ENV['RECAPTCHA_SECRET_KEY']
        recaptcha_log(:info, "reCAPTCHA not configured - skipping verification")
        return 1.0
      end

      # Blank token means client-side reCAPTCHA failed or was blocked
      return 0.0 if token.to_s.strip.empty?

      # Choose Enterprise or Standard based on env vars
      if ENV['RECAPTCHA_PROJECT_ID'] && ENV['RECAPTCHA_API_KEY']
        verify_recaptcha_enterprise(token, remote_ip, action: action)
      elsif ENV['RECAPTCHA_SECRET_KEY']
        verify_recaptcha_standard(token, remote_ip)
      else
        0.0
      end
    end

    # reCAPTCHA Enterprise verification
    def verify_recaptcha_enterprise(token, remote_ip, action: 'submit_comment')
      require 'net/http'
      require 'json'

      project_id = ENV['RECAPTCHA_PROJECT_ID']
      api_key = ENV['RECAPTCHA_API_KEY']
      site_key = ENV['RECAPTCHA_SITE_KEY']

      uri = URI.parse("https://recaptchaenterprise.googleapis.com/v1/projects/#{project_id}/assessments?key=#{api_key}")

      request_body = {
        event: {
          token: token,
          siteKey: site_key,
          expectedAction: action,
          userIpAddress: remote_ip
        }
      }

      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true

      request = Net::HTTP::Post.new(uri.request_uri, { 'Content-Type' => 'application/json' })
      request.body = request_body.to_json

      response = http.request(request)
      result = JSON.parse(response.body)

      # Check token validity and action match
      token_props = result['tokenProperties'] || {}
      risk_analysis = result['riskAnalysis'] || {}

      unless token_props['valid']
        recaptcha_log(:warn, "reCAPTCHA Enterprise: invalid token - #{token_props['invalidReason']}")
        return 0.0
      end

      if token_props['action'] != action
        recaptcha_log(:warn, "reCAPTCHA Enterprise: action mismatch - expected #{action}, got #{token_props['action']}")
        return 0.0
      end

      # Return score (0.0 = bot, 1.0 = human)
      risk_analysis['score'] || 0.0
    rescue => e
      recaptcha_log(:error, "reCAPTCHA Enterprise verification error: #{e.message}")
      0.0
    end

    # Standard reCAPTCHA v3 verification
    def verify_recaptcha_standard(token, remote_ip)
      require 'net/http'
      require 'json'

      uri = URI.parse('https://www.google.com/recaptcha/api/siteverify')
      response = Net::HTTP.post_form(uri, {
        secret: ENV['RECAPTCHA_SECRET_KEY'],
        response: token,
        remoteip: remote_ip
      })

      result = JSON.parse(response.body)

      # Return score (0.0 = bot, 1.0 = human)
      result['success'] ? result['score'] : 0.0
    rescue => e
      recaptcha_log(:error, "reCAPTCHA verification error: #{e.message}")
      0.0
    end

    # Pagination helper - extract and validate pagination parameters
    def pagination_params
      limit = params[:limit].to_i
      offset = params[:offset].to_i

      # Default limit to 20 if not provided or invalid
      limit = 20 if limit <= 0

      # Clamp limit to maximum of 100
      limit = 100 if limit > 100

      # Default offset to 0 if invalid
      offset = 0 if offset < 0

      { limit: limit, offset: offset }
    end

    # Pagination metadata helper - build pagination response object
    def pagination_metadata(total:, limit:, offset:, count:)
      {
        total: total,
        limit: limit,
        offset: offset,
        count: count
      }
    end

    # Theme CSS generation helper using Tailwind v4 @theme directive
    def generate_theme_css(theme = @theme, params_override = params)
      # Load theme config
      theme_config_path = File.join(V7CMS.gem_root, 'config', 'theme_fields.rb')
      require theme_config_path if File.exist?(theme_config_path)

      # Build theme values hash from either params (preview) or model (normal)
      theme_values = if params_override[:theme_preview]
        extract_theme_from_params(params_override, theme)
      else
        extract_theme_from_model(theme)
      end

      # Generate CSS custom properties
      css_lines = ThemeConfig::FIELDS.map do |field, config|
        value = theme_values[field]
        next if value.nil?
        next if config[:css_var].nil? # Skip fields without CSS variables (e.g., header_style, footer_style, custom_css)

        formatted_value = ThemeConfig.format_value(field, value)
        # Sanitize to prevent CSS injection via preview query params
        formatted_value = formatted_value.to_s.gsub(/[{};<>]/, '')
        "  #{config[:css_var]}: #{formatted_value};"
      end.compact

      css_lines.join("\n")
    end

    private

    # "/blog/" and "/blog" should behave the same for pages and redirects.
    def strip_trailing_slash(path)
      path = path.to_s
      path.length > 1 ? path.chomp('/') : path
    end

    # Match a redirect by its stored short_path, tolerating a trailing slash
    # in either the request or the stored path (rows saved before 0.3.9 may
    # still carry one).
    def find_redirect(request_path)
      base = strip_trailing_slash(request_path)
      # Canonical form wins over a legacy "/foo/" row, then anything else.
      candidates = [base, "#{base}/", request_path].uniq
      rows = V7CMS::Redirect.where(short_path: candidates).to_a
      candidates.lazy.map { |c| rows.find { |r| r.short_path == c } }.find(&:itself)
    end

    # Plain text for a meta description: form shortcodes removed, tags
    # dropped, entities decoded, whitespace (including non-breaking spaces)
    # collapsed, then cut to length characters. Cutting after decoding means
    # an entity is never split. The layout escapes the result when printing.
    # A space goes in at each block tag and line break, so "<p>One</p><p>Two</p>"
    # reads "One Two"; inline tags such as <em> do not split a word.
    def plain_text_excerpt(html, length = 151)
      text = html.to_s.gsub(/\[form:[a-z0-9-]+\]/, '')
      return '' if text.strip.empty?

      text = text.gsub(%r{<(?=/?(?:p|div|br|li|ul|ol|h[1-6]|blockquote|pre|hr|tr|td|th|table|figure|figcaption|section|article)\b)}i, ' <')

      Nokogiri::HTML.fragment(text).text.gsub(/[[:space:]]+/, ' ').strip[0, length]
    end

    # Items for a public list, showing what is published: title and content
    # come from each item's published version. Marked read-only because the
    # in-memory values no longer match the row. A page's hero image comes from
    # its published version too. Slug and dates are not versioned and stay live.
    def published_list_items(items)
      items.includes(:published_version).map do |item|
        version = item.published_version
        assign_published_values(item, version) if version
        item.readonly!
        item
      end
    end

    def assign_published_values(item, version)
      attrs = { title: version.title, content: version.content }
      attrs[:hero_image_url] = item.published_hero_image_url if item.is_a?(V7CMS::Page)
      item.assign_attributes(attrs)
    end

    # Path of an item in a public list: posts live at /posts/<slug>, pages at
    # /pages/<full slug path>.
    def list_item_path(item)
      if item.is_a?(V7CMS::Post)
        "/posts/#{h(item.slug)}"
      else
        "/pages/#{h(item.full_slug_path.presence || item.slug)}"
      end
    end

    # Path a page is canonically served at, whichever URL was requested.
    def page_canonical_path(page)
      "/pages/#{page.full_slug_path.presence || page.slug}"
    end

    # Absolute URL for the canonical and Open Graph tags, built only from the
    # stored site URL so a built file equals the dynamic response. Each path
    # segment is percent-encoded the way the static builder encodes it. A theme
    # preview is not a public page, so it gets none.
    def canonical_url
      site_url = configured_site_url
      return nil if site_url.blank? || @canonical_path.blank? || params[:theme_preview]

      "#{site_url}#{V7CMS::StaticSite::Renderer.encode_path(@canonical_path)}"
    end

    # The og:image address: an absolute http(s) URL as stored, a site-relative
    # path joined to the site URL, and nothing for anything else (including a
    # protocol-relative //host/path value).
    def share_image_url(value, site_url)
      image = value.to_s.strip
      return image if image.match?(%r{\Ahttps?://}i)
      return "#{site_url}#{image}" if image.match?(%r{\A/(?!/)})

      ''
    end

    # Canonical, Open Graph and Twitter tags for the page head, or an empty
    # string when there is no site URL or the route set no canonical path. It
    # starts with a newline so the head is unchanged when it is empty.
    def share_tags
      url = canonical_url
      return '' unless url

      description = @description.to_s.strip.empty? ? @settings.meta_description : @description
      image = share_image_url(@page_hero_image_url, configured_site_url)
      title = @title.to_s.strip.empty? || @canonical_path == '/' ? @settings.site_title : @title
      tags = [
        %(<link rel="canonical" href="#{h(url)}">),
        %(<meta property="og:url" content="#{h(url)}">),
        %(<meta property="og:type" content="#{@post ? 'article' : 'website'}">),
        %(<meta property="og:site_name" content="#{h(@settings.site_title)}">),
        %(<meta property="og:title" content="#{h(title)}">),
      ]
      tags << %(<meta property="og:description" content="#{h(description)}">) unless description.to_s.strip.empty?
      tags << %(<meta property="og:image" content="#{h(image)}">) unless image.empty?
      tags << %(<meta name="twitter:card" content="#{image.empty? ? 'summary' : 'summary_large_image'}">)
      "\n#{tags.map { |t| "    #{t}" }.join("\n")}"
    end

    # Sets the view variables for a public page from its published version:
    # title, content and description come from the published snapshot, so
    # draft edits to them are not shown to visitors. Not versioned, and so
    # the hero image comes from the published version too.
    def prepare_page_view(page)
      version = page.published_version
      raw_content = version ? version.content : page.content
      @page_title = version ? version.title : page.title
      @page_content, @embedded_forms = expand_form_shortcodes(raw_content)
      @page_content = responsive_content(@page_content)
      @title = @page_title
      @description = plain_text_excerpt(raw_content)
      @page_hero_image_url = page.published_hero_image_url
    end

    # Sets the view variables for a public post from its published version,
    # so draft edits are not shown to visitors.
    def prepare_post_view(version)
      @title = version.title
      @post_content, @embedded_forms = expand_form_shortcodes(version.content.to_s)
      @post_content = responsive_content(@post_content)
      @description = plain_text_excerpt(version.content)
    end

    def resolve_page(slug_path)
      # A page is reachable only at its full path. A child page has no short
      # URL unless a Redirect gives it one.
      V7CMS::Page.published.find_by(full_slug_path: slug_path)
    end

    # The one published page whose slug is this single segment, or nil when
    # there are none, several, or the path has more than one segment.
    def unique_page_with_slug(slug_path)
      return if slug_path.blank? || slug_path.include?('/')

      matches = V7CMS::Page.published.where(slug: slug_path).limit(2).to_a
      matches.first if matches.size == 1
    end

    def extract_theme_from_model(theme)
      # Load theme config
      theme_config_path = File.join(V7CMS.gem_root, 'config', 'theme_fields.rb')
      require theme_config_path if File.exist?(theme_config_path)

      # Simple: just get each field value directly from the theme model
      ThemeConfig::FIELDS.each_with_object({}) do |(field, config), hash|
        if theme.respond_to?(field)
          hash[field] = theme.send(field)
        else
          # Use default if field doesn't exist yet (pre-migration)
          hash[field] = config[:default]
        end
      end
    end

    def extract_theme_from_params(params_override, fallback_theme)
      # Load theme config
      theme_config_path = File.join(V7CMS.gem_root, 'config', 'theme_fields.rb')
      require theme_config_path if File.exist?(theme_config_path)

      # Get values from params if present, otherwise fall back to theme model
      ThemeConfig::FIELDS.each_with_object({}) do |(field, config), hash|
        # Try param as string, then symbol, then fall back to theme (with default if field missing)
        param_value = params_override[field.to_s] || params_override[field]
        if param_value
          hash[field] = param_value
        elsif fallback_theme.respond_to?(field)
          hash[field] = fallback_theme.send(field)
        else
          # Use default if field doesn't exist yet (pre-migration)
          hash[field] = config[:default]
        end
      end
    end
  end
end

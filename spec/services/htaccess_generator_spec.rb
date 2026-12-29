require 'spec_helper'

RSpec.describe HtaccessGenerator do
  let(:template_path) { HtaccessGenerator::TEMPLATE_PATH }
  let(:generator) { HtaccessGenerator.new }
  let(:output_path) { generator.output_path }

  before do
    # Ensure we have a template file for testing
    unless File.exist?(template_path)
      File.write(template_path, "# Test Template\n{{REDIRECTS}}\n# End")
    end
  end

  after do
    # Clean up generated .htaccess file after tests
    File.delete(output_path) if File.exist?(output_path)
  end

  describe '.generate' do
    it 'creates .htaccess file from template' do
      HtaccessGenerator.generate
      expect(File.exist?(output_path)).to be true
    end

    it 'replaces {{REDIRECTS}} placeholder with empty message when no redirects' do
      HtaccessGenerator.generate
      content = File.read(output_path)
      expect(content).to include('# No custom redirects configured')
      expect(content).not_to include('{{REDIRECTS}}')
    end

    it 'replaces {{REDIRECTS}} placeholder with redirect rules when redirects exist' do
      Redirect.create!(short_path: '/test', target_path: '/posts/test-post')
      Redirect.create!(short_path: '/foo', target_path: '/pages/foo-page')

      HtaccessGenerator.generate
      content = File.read(output_path)

      expect(content).to include('RewriteRule ^test/?$ /posts/test-post [R=301,L]')
      expect(content).to include('RewriteRule ^foo/?$ /pages/foo-page [R=301,L]')
      expect(content).not_to include('{{REDIRECTS}}')
    end

    it 'returns true on success' do
      expect(HtaccessGenerator.generate).to be true
    end

    it 'returns false on failure' do
      # Force an error by making the template file unreadable
      allow(File).to receive(:read).with(template_path).and_raise(Errno::ENOENT)
      expect(HtaccessGenerator.generate).to be false
    end
  end

  describe 'template content' do
    let(:template) { File.read(template_path) }

    it 'includes rewrite rules for static asset directories' do
      %w[js css patterns].each do |dir|
        expect(template).to include("RewriteRule ^#{dir}/(.*)$ /public/#{dir}/$1 [L]")
      end
    end

    it 'includes rewrite rules for pre-generated HTML directories' do
      expect(template).to include('RewriteRule ^posts/([^/.]+)/?$ /public/posts/$1/index.html [L]')
      expect(template).to include('RewriteRule ^pages/([a-z0-9-]+(/[a-z0-9-]+)*)/?$ /public/pages/$1/index.html [L]')
    end

    it 'serves the pre-built home page before the FastCGI root rule' do
      lines = template.lines.map(&:chomp)
      home = lines.index('RewriteCond %{QUERY_STRING} ^$')

      expect(home).not_to be_nil
      expect(lines[home, 3]).to eq(['RewriteCond %{QUERY_STRING} ^$',
                                    'RewriteCond %{DOCUMENT_ROOT}/public/index.html -f',
                                    'RewriteRule ^$ /public/index.html [L]',])
      expect(home).to be < lines.index('RewriteRule ^$ /index.fcgi/ [QSA,E=is_fcgi_request:1,L]')
    end

    it 'puts the pre-built home page rules in the generated file, in order, before the FastCGI root rule' do
      HtaccessGenerator.generate
      lines = File.read(output_path).lines.map(&:chomp)
      home = lines.index('RewriteCond %{QUERY_STRING} ^$')

      expect(lines[home, 3]).to eq(['RewriteCond %{QUERY_STRING} ^$',
                                    'RewriteCond %{DOCUMENT_ROOT}/public/index.html -f',
                                    'RewriteRule ^$ /public/index.html [L]',])
      expect(home).to be < lines.index('RewriteRule ^$ /index.fcgi/ [QSA,E=is_fcgi_request:1,L]')
    end

    describe 'pre-built feeds and sitemap rules' do
      def lines = template.lines.map(&:chomp)
      def rss_rule = 'RewriteRule ^feed/rss$ /public/feed/rss.built [L,E=static_xml:1]'
      def atom_rule = 'RewriteRule ^feed/atom$ /public/feed/atom.built [L,E=static_xml:1]'
      def sitemap_rule = 'RewriteRule ^sitemap\.xml$ /public/sitemap.built [L,E=static_xml:1]'
      def vanity_rule = 'RewriteRule ^([a-z0-9-]+(/[a-z0-9-]+)*)/?$ /public/pages/$1/index.html [L]'

      it 'serves each built file only when it exists, and the feeds only without a query string' do
        rss = lines.index(rss_rule)
        atom = lines.index(atom_rule)
        sitemap = lines.index(sitemap_rule)

        expect(lines[rss - 2, 2]).to eq(['RewriteCond %{QUERY_STRING} ^$', 'RewriteCond %{DOCUMENT_ROOT}/public/feed/rss.built -f'])
        expect(lines[atom - 2, 2]).to eq(['RewriteCond %{QUERY_STRING} ^$', 'RewriteCond %{DOCUMENT_ROOT}/public/feed/atom.built -f'])
        expect(lines[sitemap - 1]).to eq('RewriteCond %{DOCUMENT_ROOT}/public/sitemap.built -f')
      end

      it 'comes after the redirects and the home page rule and before the vanity and FastCGI rules' do
        home = lines.index('RewriteRule ^$ /public/index.html [L]')
        fcgi = [lines.index('RewriteRule ^$ /index.fcgi/ [QSA,E=is_fcgi_request:1,L]'),
                lines.index('RewriteRule ^(.*)$ /index.fcgi/$1 [QSA,E=is_fcgi_request:1,L]'),]

        [rss_rule, atom_rule, sitemap_rule].each do |rule|
          idx = lines.index(rule)
          expect(idx).to be > lines.index('{{REDIRECTS}}')
          expect(idx).to be > home
          expect(idx).to be < lines.index(vanity_rule)
          fcgi.each { |line| expect(idx).to be < line }
        end
      end

      it 'revalidates them like built HTML' do
        expect(template).to include('Header set Cache-Control "no-cache" env=REDIRECT_static_xml')
        expect(lines.index('Header set Cache-Control "no-cache" env=REDIRECT_static_xml')).to be > lines.index('<FilesMatch "\.html$">')
      end

      it 'never uses the T= flag, which Apache ignores in .htaccess context' do
        expect(template).not_to match(/\[[^\]\n]*\bT=/)
      end

      it 'sets the content types by file name' do
        {
          'rss.built' => 'application/rss+xml; charset=utf-8',
          'atom.built' => 'application/atom+xml; charset=utf-8',
          'sitemap.built' => 'application/xml; charset=utf-8',
        }.each do |name, type|
          expect(template).to include(%(<Files "#{name}">\n    ForceType "#{type}"\n</Files>))
        end
      end

      it 'compresses the feed types' do
        expect(template).to match(%r{AddOutputFilterByType DEFLATE .*application/rss\+xml})
        expect(template).to match(%r{AddOutputFilterByType DEFLATE .*application/atom\+xml})
      end

      it 'says /sitemap.xml is served only from the built file' do
        expect(template).to include('Under Apache /sitemap.xml is only ever served from the built file')
      end

      it 'does not change the vanity rule exclusions or the blocking rules' do
        expect(template).to include('RewriteCond %{REQUEST_URI} !^/(api|auth|admin|feed|health|posts|pages|forms|upload|js|css|patterns|public)(/|$)')
        expect(template).to include('RedirectMatch 404 /.+/.+\.xml$')
      end

      it 'no longer says the app is the only place the feeds come from' do
        expect(template).not_to include('feeds are served by the app at /feed/rss and /feed/atom')
        expect(template).not_to include('served dynamically through')
      end
    end

    describe 'vanity URL rule' do
      def lines = template.lines.map(&:chomp)
      def rule = 'RewriteRule ^([a-z0-9-]+(/[a-z0-9-]+)*)/?$ /public/pages/$1/index.html [L]'
      def prefixes = %w[api auth admin feed health posts pages forms upload js css patterns public]

      it 'serves a pre-built page at its vanity URL' do
        idx = lines.index(rule)

        expect(idx).not_to be_nil
        expect(lines[idx - 4, 4]).to eq([
                                          "RewriteCond %{REQUEST_URI} !^/(#{prefixes.join('|')})(/|$)",
                                          'RewriteCond %{REQUEST_FILENAME} !-f',
                                          'RewriteCond %{REQUEST_FILENAME} !-d',
                                          'RewriteCond %{DOCUMENT_ROOT}/public/pages/$1/index.html -f',
                                        ])
      end

      it 'excludes every app prefix' do
        cond = lines.find { |l| l.start_with?('RewriteCond %{REQUEST_URI} !^/(') }

        prefixes.each { |p| expect(cond).to match(/[(|]#{p}[|)]/) }
      end

      it 'comes after the redirects, posts and pages rules and before the FastCGI root rule and catch-all' do
        idx = lines.index(rule)

        expect(idx).to be > lines.index('{{REDIRECTS}}')
        expect(idx).to be > lines.index('RewriteRule ^posts/([^/.]+)/?$ /public/posts/$1/index.html [L]')
        expect(idx).to be > lines.index('RewriteRule ^pages/([a-z0-9-]+(/[a-z0-9-]+)*)/?$ /public/pages/$1/index.html [L]')
        expect(idx).to be < lines.index('RewriteRule ^$ /index.fcgi/ [QSA,E=is_fcgi_request:1,L]')
        expect(idx).to be < lines.index('RewriteRule ^(.*)$ /index.fcgi/$1 [QSA,E=is_fcgi_request:1,L]')
      end
    end

    describe 'routing to the app and the pre-built 404' do
      let(:generated) do
        HtaccessGenerator.generate
        File.read(output_path)
      end

      def lines = generated.lines.map(&:chomp)

      def app_block
        ['# Send a request to the app only for paths it serves. Each built file is',
         '# served by a rule above; a real file or directory is served by Apache.',
         'RewriteCond %{REQUEST_URI} ^/(api|auth|forms|upload|health|feed|posts|pages)(/|$) [OR]',
         'RewriteCond %{REQUEST_URI} ^/api-docs\.html$',
         'RewriteCond %{REQUEST_FILENAME} !-f',
         'RewriteCond %{REQUEST_FILENAME} !-d',
         'RewriteRule ^(.*)$ /index.fcgi/$1 [QSA,E=is_fcgi_request:1,L]',]
      end

      def not_found_block
        ['# Anything else that is not a real file or directory does not exist. Apache',
         '# answers 404 with the pre-built page, without starting the app.',
         'RewriteCond %{REQUEST_FILENAME} !-f',
         'RewriteCond %{REQUEST_FILENAME} !-d',
         'RewriteRule ^ - [R=404,L]',]
      end

      def public_files_block
        ['# Any other file the site keeps in public/ (a favicon, images) is served from',
         '# there.',
         'RewriteCond %{REQUEST_FILENAME} !-f',
         'RewriteCond %{DOCUMENT_ROOT}/public/$1 -f',
         'RewriteRule ^(.+)$ /public/$1 [L]',]
      end

      it 'blocks template source: the views directory and .erb files' do
        expect(lines).to include('RedirectMatch 404 ^/(db|spec|config|app|lib|test|bin|tmp|log|vendor|views)/')
        expect(lines).to include('RedirectMatch 404 \.(rb|ru|rake|erb)$')
        expect(lines).to include('<FilesMatch "\.(rb|ru|rake|erb)$">')
      end

      it 'keeps the list of app prefixes in one constant' do
        expect(HtaccessGenerator::APP_PREFIXES).to eq(%w[api auth forms upload health feed posts pages])
        expect(HtaccessGenerator::APP_PREFIXES).to be_frozen
      end

      it 'leaves a placeholder in the template, never a copy of the list' do
        expect(template).to include('{{APP_PREFIXES}}')
        expect(template).not_to include('api|auth|forms|upload|health|feed|posts|pages')
      end

      it 'substitutes the list into the generated file' do
        expect(generated).not_to include('{{APP_PREFIXES}}')
        expect(generated).to include("^/(#{HtaccessGenerator::APP_PREFIXES.join('|')})(/|$) [OR]")
      end

      it 'ends with the app block and then the not-found block, after the vanity rule' do
        vanity = lines.index('RewriteRule ^([a-z0-9-]+(/[a-z0-9-]+)*)/?$ /public/pages/$1/index.html [L]')
        app = lines.index(app_block.first)

        expect(app).to be > vanity
        expect(lines[lines.size - not_found_block.size, not_found_block.size]).to eq(not_found_block)
        expect(lines.index('RewriteRule ^$ /index.fcgi/ [QSA,E=is_fcgi_request:1,L]')).to be < app
      end

      it 'serves other files kept in public/ right after the app block' do
        public_files = lines.index(public_files_block.first)

        expect(public_files).to eq(lines.index(app_block.first) + app_block.size + 1)
        expect(lines[public_files, public_files_block.size]).to eq(public_files_block)
      end

      it 'guards the error document once, after the OAuth pass-through and before the redirects' do
        guard = 'RewriteRule ^(public/404\.built|error/offline\.html|error/(400|401|403|404|500|503)\.(html|shtml|php))$ - [L]'
        source = template.lines.map(&:chomp)

        expect(source.count(guard)).to eq(1)
        expect(source.index(guard)).to be > source.index('RewriteRule .* - [L]')
        expect(source.index(guard)).to be < source.index('{{REDIRECTS}}')
        expect(source.index(guard)).to be < source.index('RewriteRule ^admin/?$ /public/admin/index.html [L]')
      end

      it 'no longer sends every other path to the app' do
        expect(generated.scan('RewriteRule ^(.*)$ /index.fcgi/$1').size).to eq(1)
        expect(generated).not_to include('Route everything else through index.fcgi')
        last_rewrite = lines.grep(/\ARewriteRule/).last
        expect(last_rewrite).to eq('RewriteRule ^ - [R=404,L]')
      end

      it 'serves the pre-built 404 page as the error document' do
        expect(lines).to include('ErrorDocument 404 /public/404.built')
        expect(lines.index('ErrorDocument 404 /public/404.built')).to be > lines.index('RewriteEngine On')
      end

      it 'leaves the vanity rule exclusions as they were' do
        expect(generated).to include('RewriteCond %{REQUEST_URI} !^/(api|auth|admin|feed|health|posts|pages|forms|upload|js|css|patterns|public)(/|$)')
      end
    end

    describe 'route coverage' do
      # First path segments the app routes that are not in APP_PREFIXES, with
      # the reason each is safe. A route outside both lists would be answered
      # 404 by Apache without ever reaching the app.
      let(:exempt_first_segments) do
        {
          '' => 'the root path: its own rule sends it to the app',
          'admin' => 'served from public/admin/ by a rewrite rule',
          'js' => 'served as files from public/js/ by a rewrite rule',
          'api-docs.html' => 'has its own condition in the app block',
          'sitemap.xml' => 'served from the built sitemap; the .xml rules block it otherwise (unchanged)',
          'api-spec.json' => 'blocked by the .json rule (unchanged); /api/spec is the reachable form',
          '404.html' => 'the route the builder renders the not-found page from; Apache serves 404.built',
          '*' => 'the vanity page catch-all: pages are served from built files',
          'test' => 'not an app route: other specs register /test/... routes on the app class',
        }
      end

      def first_segment(pattern)
        # Sinatra patterns are Mustermann objects; their string form is the route.
        path = pattern.to_s
        path.split('/', 2).last.to_s.split('/').first.to_s
      end

      it 'sends every route to the app, or lists why it does not' do
        verbs = V7CMS::Application.routes
        offenders = verbs.flat_map do |verb, routes|
          routes.filter_map do |pattern, *|
            segment = first_segment(pattern)
            next if HtaccessGenerator::APP_PREFIXES.include?(segment) || exempt_first_segments.key?(segment)

            "#{verb} #{pattern}"
          end
        end

        expect(offenders).to be_empty, <<~MESSAGE
          These routes begin with a path segment that Apache would answer with 404 without starting the app:
            #{offenders.uniq.join("\n  ")}
          Add the first segment to HtaccessGenerator::APP_PREFIXES (and so to the app block in htaccess.template),
          or to exempt_first_segments in this spec with the reason Apache serves it another way.
        MESSAGE
      end
    end

    it 'sets long cache for static asset file types' do
      expect(template).to match(/FilesMatch.*js\|css\|wasm/)
      expect(template).to include('max-age=2592000')
    end

    it 'makes browsers revalidate built HTML files' do
      block = template[%r{<FilesMatch "\\\.html\$">.*?</FilesMatch>}m]

      expect(block).to include('Header set Cache-Control "no-cache"')
      expect(block).not_to include('max-age')
    end

    it 'sends the built not-found page as UTF-8 HTML that browsers revalidate' do
      block = template[%r{<Files "404\.built">.*?</Files>}m]

      expect(block).to include('ForceType "text/html; charset=utf-8"')
      expect(block).to include('Header set Cache-Control "no-cache"')
    end

    it 'keeps the one hour cache for theme.css' do
      expect(template[%r{<Files "theme\.css">.*?</Files>}m]).to include('max-age=3600')
    end

    it 'disables caching for FCGI responses via rewrite rule env var' do
      expect(template).to include('no-cache, no-store, must-revalidate')
      expect(template).to include('env=REDIRECT_is_fcgi_request')
      expect(template).to include('E=is_fcgi_request:1')
    end

    it 'disables mod_expires to prevent conflicting cache headers' do
      expect(template).to include('ExpiresActive Off')
    end

    it 'does not blanket no-cache JS or CSS files' do
      # The old template had a FilesMatch for .html|js|css with no-cache
      # This should no longer exist
      expect(template).not_to match(/FilesMatch.*html\|js\|css.*\n.*no-cache/)
    end

    describe 'well-known public files are not blocked' do
      # Pull every RedirectMatch 404 pattern out of the template and evaluate it
      # the way Apache would (PCRE, matched against the URL path).
      let(:blocked_patterns) do
        template.scan(/^RedirectMatch 404 (\S+)$/).flatten.map { |pat| Regexp.new(pat) }
      end

      def blocked?(path)
        blocked_patterns.any? { |re| re.match?(path) }
      end

      it 'lets robots.txt through while still blocking other text files' do
        expect(blocked?('/robots.txt')).to be false
        expect(blocked?('/notes.txt')).to be true
        expect(blocked?('/docs/robots.txt.bak')).to be true
      end

      it 'lets the root .well-known through while still blocking other dotfiles' do
        expect(blocked?('/.well-known/acme-challenge/abc123')).to be false
        expect(blocked?('/.well-known/security.txt')).to be false
        expect(blocked?('/uploads/.well-known/acme-challenge/x')).to be true
        expect(blocked?('/.env')).to be true
        expect(blocked?('/.git/HEAD')).to be true
      end

      it 'lets robots.txt and .well-known through at their internal public/ targets' do
        allowed = %w[/public/robots.txt /public/.well-known/acme-challenge/abc123 /public/.well-known/security.txt]

        expect(allowed.select { |path| blocked?(path) }).to be_empty
      end

      it 'still blocks other dotfiles and text files under public/' do
        denied = %w[/public/notes.txt /public/docs/robots.txt /public/.env /public/.git/HEAD
                    /public/uploads/.well-known/x /public/sub/.well-known/x]

        expect(denied.reject { |path| blocked?(path) }).to be_empty
      end

      it 'blocks dotfiles and dot-directories nested inside .well-known' do
        denied = %w[/.well-known/.env /.well-known/acme-challenge/.git/HEAD
                    /public/.well-known/.env /public/.well-known/x/.hidden/y]

        expect(denied.reject { |path| blocked?(path) }).to be_empty
      end

      it 'exempts the robots.txt basename from the FilesMatch text-file deny block' do
        # FilesMatch is evaluated against the basename only
        pattern = template[/<FilesMatch "([^"]*txt[^"]*)">\s*<IfModule mod_authz_core\.c>\s*Require all denied/, 1]
        expect(pattern).not_to be_nil
        deny = Regexp.new(pattern)
        expect(deny.match?('robots.txt')).to be false
        expect(deny.match?('notes.txt')).to be true
        expect(deny.match?('README.md')).to be true
      end

      describe 'text and JSON files in the root .well-known directory' do
        def allow
          Regexp.new(template[%r{<If "%\{REQUEST_URI\} =~ m#([^#]+)#">\s*Require all granted\s*</If>}, 1])
        end

        def json_block
          Regexp.new(template[/^RedirectMatch 404 (\S*yml\|yaml\|json\S*)$/, 1])
        end

        it 'allows them again by path, also at the internal public/ target' do
          %w[/.well-known/security.txt /.well-known/mta-sts.txt /.well-known/assetlinks.json
             /public/.well-known/security.txt /.well-known/sub/x.json].each do |path|
            expect(allow.match?(path)).to be(true), path
          end
        end

        it 'does not allow the same file types anywhere else, or other types there' do
          %w[/notes.txt /data.json /docs/.well-known/security.txt /public/notes.txt
             /.well-known/notes.md /.well-known/conf.yml /.well-known/change-password].each do |path|
            expect(allow.match?(path)).to be(false), path
          end
        end

        it 'exempts .json there from the configuration-file block and nothing else' do
          expect(json_block.match?('/.well-known/assetlinks.json')).to be false
          expect(json_block.match?('/public/.well-known/gpc.json')).to be false
          expect(json_block.match?('/data.json')).to be true
          expect(json_block.match?('/.well-known/conf.yml')).to be true
          expect(json_block.match?('/x/.well-known/a.json')).to be true
        end
      end
    end

    it 'sends HSTS only on HTTPS responses' do
      expect(template).to match(/Header always set Strict-Transport-Security "max-age=\d+" env=HTTPS/)
    end

    it 'sets baseline security headers for static responses' do
      expect(template).to include('Header always set X-Content-Type-Options "nosniff"')
      expect(template).to include('Header always set X-Frame-Options "SAMEORIGIN"')
      expect(template).to include('Header always set Referrer-Policy "strict-origin-when-cross-origin"')
    end

    it 'drops the client-supplied X-Forwarded-Host header (CVE-2024-21510 mitigation)' do
      expect(template).to match(/^RequestHeader unset X-Forwarded-Host$/)
    end

    it 'unsets app-provided security headers in both tables before setting them, to avoid duplicates' do
      %w[X-Content-Type-Options X-Frame-Options].each do |name|
        expect(template).to include("Header always unset #{name}")
        expect(template).to include("Header unset #{name}")
        expect(template.index("Header always unset #{name}")).to be < template.index("Header always set #{name}")
      end
    end

    it 'includes gzip compression rules' do
      expect(template).to include('mod_deflate')
      expect(template).to include('AddOutputFilterByType DEFLATE')
    end
  end

  describe '#escape_path' do
    it 'removes leading slash' do
      expect(generator.send(:escape_path, '/test')).to eq('test')
    end

    it 'escapes special regex characters' do
      expect(generator.send(:escape_path, '/test.html')).to include('\\.')
    end

    it 'escapes question marks' do
      expect(generator.send(:escape_path, '/test?')).to include('\\?')
    end

    it 'escapes asterisks' do
      expect(generator.send(:escape_path, '/test*')).to include('\\*')
    end

    it 'escapes square brackets' do
      expect(generator.send(:escape_path, '/test[0]')).to include('\\[')
      expect(generator.send(:escape_path, '/test[0]')).to include('\\]')
    end
  end

  describe '#build_redirects_block' do
    it 'returns "no redirects" message when no redirects exist' do
      result = generator.send(:build_redirects_block)
      expect(result).to eq('# No custom redirects configured')
    end

    it 'builds redirect rules ordered by short_path' do
      Redirect.create!(short_path: '/zzz', target_path: '/posts/zzz')
      Redirect.create!(short_path: '/aaa', target_path: '/posts/aaa')
      Redirect.create!(short_path: '/mmm', target_path: '/posts/mmm')

      result = generator.send(:build_redirects_block)
      lines = result.split("\n")

      expect(lines.length).to eq(3)
      expect(lines[0]).to include('aaa')
      expect(lines[1]).to include('mmm')
      expect(lines[2]).to include('zzz')
    end

    it 'generates correct RewriteRule format' do
      Redirect.create!(short_path: '/pricing', target_path: '/posts/pricing-page')

      result = generator.send(:build_redirects_block)
      expect(result).to eq('RewriteRule ^pricing/?$ /posts/pricing-page [R=301,L]')
    end

    it 'emits one rule when legacy rows exist for both /foo and /foo/' do
      Redirect.create!(short_path: '/dup', target_path: '/pages/dup')
      legacy = Redirect.create!(short_path: '/dup-tmp', target_path: '/pages/dup')
      legacy.update_column(:short_path, '/dup/')

      result = generator.send(:build_redirects_block)
      expect(result.lines.grep(/\^dup/).length).to eq(1)
    end

    it 'does not double the optional trailing slash when short_path already ends with one' do
      Redirect.create!(short_path: '/legacy/', target_path: '/pages/legacy')

      result = generator.send(:build_redirects_block)
      expect(result).to eq('RewriteRule ^legacy/?$ /pages/legacy [R=301,L]')
    end
  end
end

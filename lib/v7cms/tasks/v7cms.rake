# frozen_string_literal: true

require 'fileutils'
require_relative '../services/entry_script'
require_relative '../services/offline_switch'

namespace :v7cms do
  desc 'Generate initial project files for a v7cms installation'
  task :setup do
    # Allow override via PROJECT_ROOT env var for testing
    # Check if V7CMS is fully loaded (has project_root method) or just partially defined
    project_root = ENV['PROJECT_ROOT'] || (defined?(V7CMS) && V7CMS.respond_to?(:project_root) ? V7CMS.project_root : Dir.pwd)

    puts "Setting up v7cms project in #{project_root}..."
    puts

    # Generate .env.example
    env_example = File.join(project_root, '.env.example')
    unless File.exist?(env_example)
      File.write(env_example, <<~ENV)
        # v7cms Configuration
        # Copy this file to .env and fill in your values

        # Required: Session secret (generate with: ruby -rsecurerandom -e 'puts SecureRandom.hex(32)')
        SESSION_SECRET=

        # OAuth Providers (at least one required for admin access)
        # Google OAuth: https://console.cloud.google.com/
        GOOGLE_CLIENT_ID=
        GOOGLE_CLIENT_SECRET=

        # GitHub OAuth: https://github.com/settings/developers
        GITHUB_CLIENT_ID=
        GITHUB_CLIENT_SECRET=

        # Required: Comma-separated list of admin email addresses
        ADMIN_EMAILS=your-email@example.com

        # Optional: reCAPTCHA v3 for comment spam prevention
        # https://www.google.com/recaptcha/admin
        RECAPTCHA_SITE_KEY=
        RECAPTCHA_SECRET_KEY=

        # Optional: Custom database path (default: db/ in project root)
        # DATABASE_PATH=/custom/path/to/db

        # Optional: Environment (development, test, production)
        # RACK_ENV=development
      ENV
      puts "  Created #{env_example}"
    else
      puts "  Skipped #{env_example} (already exists)"
    end

    # Generate config/database.yml.example
    config_dir = File.join(project_root, 'config')
    FileUtils.mkdir_p(config_dir)
    db_example = File.join(config_dir, 'database.yml.example')
    unless File.exist?(db_example)
      File.write(db_example, <<~YAML)
        # Database Configuration
        # Copy this file to database.yml to customize database settings
        # If not present, v7cms will use SQLite in the db/ directory

        development:
          adapter: sqlite3
          database: db/development.sqlite3
          pool: 5
          timeout: 5000

        test:
          adapter: sqlite3
          database: db/test.sqlite3
          pool: 5
          timeout: 5000

        production:
          adapter: sqlite3
          database: db/production.sqlite3
          pool: 5
          timeout: 5000

        # For PostgreSQL (requires 'pg' gem):
        # production:
        #   adapter: postgresql
        #   host: localhost
        #   database: v7cms_production
        #   username: your_username
        #   password: your_password
        #   pool: 5
      YAML
      puts "  Created #{db_example}"
    else
      puts "  Skipped #{db_example} (already exists)"
    end

    # Generate .gitignore
    gitignore = File.join(project_root, '.gitignore')
    unless File.exist?(gitignore)
      File.write(gitignore, <<~GITIGNORE)
        # Environment and secrets
        .env
        .env.local
        .env.*.local

        # Database files
        *.sqlite3
        *.sqlite3-shm
        *.sqlite3-wal
        db/*.sqlite3
        db/*.db

        # Configuration (may contain secrets)
        config/database.yml

        # Generated files
        public/css/output.css
        public/css/theme.css
        public/index.html
        public/posts/
        public/pages/
        public/feed/
        public/sitemap.built
        public/404.built
        .htaccess

        # Ruby/Bundler
        .bundle/
        vendor/bundle/
        Gemfile.lock

        # Logs
        *.log
        log/

        # Temporary files
        tmp/
        *.tmp
        *.swp
        *~
        .byebug_history

        # OS files
        .DS_Store
        Thumbs.db

        # IDE/Editor files
        .idea/
        .vscode/
        *.sublime-project
        *.sublime-workspace
      GITIGNORE
      puts "  Created #{gitignore}"
    else
      puts "  Skipped #{gitignore} (already exists)"
    end

    # Create db directory
    db_dir = File.join(project_root, 'db')
    unless File.directory?(db_dir)
      FileUtils.mkdir_p(db_dir)
      puts "  Created #{db_dir}/"
    end

    # Create config.ru if it doesn't exist
    config_ru = File.join(project_root, 'config.ru')
    unless File.exist?(config_ru)
      File.write(config_ru, <<~RUBY)
        # frozen_string_literal: true

        require 'v7cms'

        run V7CMS::Application
      RUBY
      puts "  Created #{config_ru}"
    else
      puts "  Skipped #{config_ru} (already exists)"
    end

    # Create or update Rakefile
    # Overwrite if it exists but is missing sinatra-activerecord (minimal bootstrap Rakefile)
    rakefile = File.join(project_root, 'Rakefile')
    rakefile_content = <<~RUBY
      # frozen_string_literal: true

      require 'v7cms'

      # Load v7cms rake tasks
      require 'v7cms/tasks'

      # Load sinatra-activerecord rake tasks
      require 'sinatra/activerecord/rake'

      namespace :db do
        task :load_config do
          require 'v7cms'
        end
      end
    RUBY

    if File.exist?(rakefile)
      existing_content = File.read(rakefile)
      if existing_content.include?('sinatra/activerecord/rake')
        puts "  Skipped #{rakefile} (already complete)"
      else
        File.write(rakefile, rakefile_content)
        puts "  Updated #{rakefile} (added database tasks)"
      end
    else
      File.write(rakefile, rakefile_content)
      puts "  Created #{rakefile}"
    end

    # __dir__ is lib/v7cms/tasks, so go up to lib/v7cms for templates
    templates_dir = File.expand_path('../templates', __dir__)

    # Copy setup.php for production FastCGI deployment
    setup_php = File.join(project_root, 'setup.php')
    unless File.exist?(setup_php)
      source_setup_php = File.join(templates_dir, 'setup.php')

      if File.exist?(source_setup_php)
        FileUtils.cp(source_setup_php, setup_php)
        puts "  Created #{setup_php}"
      else
        puts "  Warning: setup.php template not found in gem"
      end
    else
      puts "  Skipped #{setup_php} (already exists)"
    end

    # Copy index.fcgi for production FastCGI deployment
    index_fcgi = File.join(project_root, 'index.fcgi')
    unless File.exist?(index_fcgi)
      source_index_fcgi = File.join(templates_dir, 'index.fcgi')

      if File.exist?(source_index_fcgi)
        FileUtils.cp(source_index_fcgi, index_fcgi)
        FileUtils.chmod(0o755, index_fcgi)
        puts "  Created #{index_fcgi}"
      else
        puts "  Warning: index.fcgi template not found in gem"
      end
    else
      puts "  Skipped #{index_fcgi} (already exists)"
      if V7CMS::EntryScript.new(project_root: project_root, template: File.join(templates_dir, 'index.fcgi')).outdated?
        puts '  This index.fcgi is older than the gem\'s template: run `rake v7cms:fcgi` to update it (the shebang is kept)'
      end
    end

    # Add fcgi gem to Gemfile for FastCGI deployment (Linux only)
    gemfile_path = File.join(project_root, 'Gemfile')
    if File.exist?(gemfile_path)
      gemfile_content = File.read(gemfile_path)
      unless gemfile_content.include?('fcgi')
        fcgi_line = "\n# FastCGI support for production (only installed on Linux)\ninstall_if -> { RUBY_PLATFORM =~ /linux/ } do\n  gem 'fcgi'\nend\n"
        File.write(gemfile_path, gemfile_content + fcgi_line)
        puts "  Updated #{gemfile_path} (added fcgi gem for FastCGI)"
      else
        puts "  Skipped #{gemfile_path} (fcgi already present)"
      end
    end

    puts
    puts 'Setup complete!'
    puts
    puts 'Next steps:'
    puts '  1. Copy .env.example to .env and configure your settings'
    puts '  2. Copy config/database.yml.example to config/database.yml (optional)'
    puts '  3. Run: bundle exec rake v7cms:install_migrations'
    puts '  4. Run: bundle exec rake db:migrate'
    puts '  5. Run: bundle exec rackup'
    puts
    puts 'For production FastCGI deployment:'
    puts '  - Visit setup.php in your browser to auto-configure Ruby paths'
    puts '  - Or manually update the shebang in index.fcgi'
    puts
  end

  desc 'Update index.fcgi from the gem template, keeping its shebang (restart the app processes afterwards)'
  task :fcgi do
    require 'v7cms'

    # The same project root v7cms:htaccess uses (the current directory), never
    # a different one picked by an environment variable.
    project_root = V7CMS.project_root

    begin
      puts V7CMS::EntryScript.new(project_root: project_root).refresh
    rescue V7CMS::EntryScript::Error => e
      abort "Error: #{e.message}"
    end
  end

  desc 'Take the site offline: Apache answers every request with 503 and the offline page'
  task :offline do
    switch = V7CMS::OfflineSwitch.new(project_root: offline_switch_root)
    switch.offline!
    puts "The site is offline (#{switch.flag_path}). Bring it back with: rake v7cms:online"
    unless switch.wired?
      puts 'The .htaccess here has no rule for the offline switch, so nothing has changed yet. ' \
           'Run: rake v7cms:htaccess'
    end
  end

  desc 'Bring the site back online after v7cms:offline'
  task :online do
    V7CMS::OfflineSwitch.new(project_root: offline_switch_root).online!
    puts 'The site is online.'
  end

  # The two tasks above load nothing of the app (not even `require 'v7cms'`),
  # so a site whose app no longer starts can still be switched. The project
  # root is the one the other tasks use when the gem is already loaded, and the
  # current directory otherwise, which is its default.
  def offline_switch_root
    V7CMS.respond_to?(:project_root) ? V7CMS.project_root : Dir.pwd
  end

  desc 'Generate .htaccess file for Apache/FastCGI deployment'
  task :htaccess do
    require 'v7cms'

    project_root = V7CMS.project_root
    htaccess_path = File.join(project_root, '.htaccess')

    # Use the namespaced HtaccessGenerator
    if defined?(V7CMS::HtaccessGenerator)
      V7CMS::HtaccessGenerator.generate
      puts "Generated #{htaccess_path}"
    else
      puts 'Error: V7CMS::HtaccessGenerator not available'
      exit 1
    end
  end

  # Shared by v7cms:build and v7cms:regenerate. Returns true when every path
  # built. Loads .env first, whatever RACK_ENV is: lib/v7cms.rb skips it in
  # production, and a build would then bake empty keys into every page.
  static_build = lambda do
    begin
      require 'dotenv'
      Dotenv.load
    rescue LoadError
      nil
    end
    require 'v7cms'

    puts 'Building static site...'
    result = V7CMS::StaticSite.build_all
    puts "  #{result[:built].size} built, #{result[:removed].size} removed, #{result[:failed].size} failed"
    result[:failed].each { |path| puts "  FAILED: #{path}" }
    result[:failed].empty?
  end

  desc 'Build every static file and remove files that no longer belong to the site (exits 1 if any path fails)'
  task :build do
    abort 'Static build finished with failures' unless static_build.call
  end

  desc 'Same build as v7cms:build, but reports failures and exits 0 so deploy chains keep going'
  task :regenerate do
    puts 'WARNING: static build had failures; failed paths keep their previous file, or are served dynamically if they had none' unless static_build.call
  rescue StandardError => e
    puts "WARNING: static build raised #{e.class}: #{e.message}; run `rake v7cms:build` for details"
  end

  desc 'Copy migrations from gem to project (use FORCE=true to overwrite changed migrations)'
  task :install_migrations do
    require 'v7cms'
    require 'digest'

    gem_migrations = File.join(V7CMS.gem_root, 'db', 'migrate')
    project_migrations = File.join(V7CMS.project_root, 'db', 'migrate')
    force = ENV['FORCE'] == 'true'

    unless File.directory?(gem_migrations)
      puts "Error: No migrations found in gem at #{gem_migrations}"
      exit 1
    end

    FileUtils.mkdir_p(project_migrations)

    copied = 0
    updated = 0
    skipped = 0

    Dir.glob(File.join(gem_migrations, '*.rb')).each do |migration|
      filename = File.basename(migration)
      target = File.join(project_migrations, filename)

      if File.exist?(target)
        # Compare file contents using MD5 hash
        gem_hash = Digest::MD5.file(migration).hexdigest
        project_hash = Digest::MD5.file(target).hexdigest

        if gem_hash == project_hash
          skipped += 1
        elsif force
          FileUtils.cp(migration, target)
          updated += 1
          puts "  Updated: #{filename}"
        else
          puts "  Changed: #{filename} (use FORCE=true to update)"
          skipped += 1
        end
      else
        FileUtils.cp(migration, target)
        copied += 1
        puts "  Copied: #{filename}"
      end
    end

    puts
    puts "Migrations: #{copied} copied, #{updated} updated, #{skipped} unchanged"
    if updated > 0 || copied > 0
      puts "Run 'bundle exec rake db:migrate' to apply migrations"
    end
  end

  desc 'Link or copy public assets (js, css, admin) from gem to project'
  task :assets do
    require 'v7cms'

    gem_public = File.join(V7CMS.gem_root, 'lib', 'v7cms', 'public')
    project_public = File.join(V7CMS.project_root, 'public')

    unless File.directory?(gem_public)
      puts "Error: Gem public folder not found at #{gem_public}"
      exit 1
    end

    FileUtils.mkdir_p(project_public)

    # Directories where client apps may have their own files — use file-level symlinks
    merge_dirs = %w[js css]
    # Directories that are gem-only — symlink the whole directory
    dir_symlinks = %w[admin]
    # Files earlier versions symlinked into public/ but that are now served
    # only through the app (api-docs.html is admin-only) — remove stale symlinks
    legacy_symlinks = %w[api-docs.html]

    linked = 0
    skipped = 0

    # File-level symlinks: create real directory, symlink each gem file
    merge_dirs.each do |dir|
      source_dir = File.join(gem_public, dir)
      target_dir = File.join(project_public, dir)
      next unless File.directory?(source_dir)

      # Migrate old directory symlink to real directory
      FileUtils.rm(target_dir) if File.symlink?(target_dir)

      FileUtils.mkdir_p(target_dir)

      Dir.glob(File.join(source_dir, '*')).each do |source_file|
        filename = File.basename(source_file)
        target_file = File.join(target_dir, filename)

        if File.symlink?(target_file) && File.readlink(target_file) == source_file
          skipped += 1
          next
        end

        # Only replace if it's a symlink (gem-managed). Never touch non-symlink client files.
        if File.symlink?(target_file)
          FileUtils.rm(target_file)
        elsif File.exist?(target_file)
          skipped += 1
          next
        end

        begin
          File.symlink(source_file, target_file)
          linked += 1
          puts "  Linked: #{dir}/#{filename} -> #{source_file}"
        rescue NotImplementedError, Errno::EACCES
          FileUtils.cp(source_file, target_file)
          linked += 1
          puts "  Copied: #{dir}/#{filename}"
        end
      end
    end

    # Directory symlinks: symlink the whole directory (gem-only content)
    dir_symlinks.each do |dir|
      source = File.join(gem_public, dir)
      target = File.join(project_public, dir)
      next unless File.exist?(source)

      if File.symlink?(target) && File.readlink(target) == source
        skipped += 1
        next
      end

      FileUtils.rm_rf(target) if File.exist?(target) || File.symlink?(target)

      begin
        File.symlink(source, target)
        linked += 1
        puts "  Linked: #{dir} -> #{source}"
      rescue NotImplementedError, Errno::EACCES
        FileUtils.cp_r(source, target)
        linked += 1
        puts "  Copied: #{dir}"
      end
    end

    # Legacy symlinks: only remove symlinks, never a client's own file
    legacy_symlinks.each do |file|
      target = File.join(project_public, file)
      next unless File.symlink?(target)

      FileUtils.rm_f(target)
      puts "  Removed stale symlink: #{file}"
    end

    puts
    puts "Assets: #{linked} linked, #{skipped} unchanged"
    puts
    puts "Public assets are now available at #{project_public}"
  end

  desc 'Show v7cms version'
  task :version do
    require_relative '../version'
    puts "v7cms #{V7CMS::VERSION}"
  end

  desc 'Import existing uploads into the assets database'
  task :import_assets do
    require_relative '../../v7cms'

    upload_dir = File.join(V7CMS.project_root, 'upload')

    unless Dir.exist?(upload_dir)
      puts "Upload directory not found: #{upload_dir}"
      exit 1
    end

    puts "Scanning #{upload_dir} for assets..."

    imported = 0
    skipped = 0
    errors = 0
    batch = []

    # Determine allowed extensions from content types
    extension_map = {
      '.jpg' => 'image/jpeg',
      '.jpeg' => 'image/jpeg',
      '.png' => 'image/png',
      '.gif' => 'image/gif',
      '.webp' => 'image/webp',
      '.svg' => 'image/svg+xml',
      '.pdf' => 'application/pdf',
      '.doc' => 'application/msword',
      '.docx' => 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      '.xls' => 'application/vnd.ms-excel',
      '.xlsx' => 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      '.mp3' => 'audio/mpeg',
      '.mp4' => 'video/mp4',
      '.zip' => 'application/zip'
    }

    Dir.glob(File.join(upload_dir, '**', '*')).each do |file_path|
      next if File.directory?(file_path)

      storage_key = file_path.delete_prefix("#{upload_dir}/")
      next if storage_key.start_with?('.cache/', "#{V7CMS::ImageVariants::DIR}/")

      ext = File.extname(file_path).downcase

      # Skip unsupported file types
      content_type = extension_map[ext]
      unless content_type
        puts "  Skipped (unsupported type): #{storage_key}"
        skipped += 1
        next
      end

      # Skip if already in database
      if V7CMS::Asset.exists?(storage_key: storage_key)
        skipped += 1
        next
      end

      begin
        file_size = File.size(file_path)
        filename = File.basename(file_path)

        # Get dimensions for images
        width, height = nil, nil
        if content_type.start_with?('image/') && !content_type.include?('svg')
          size = V7CMS::ImageVariants.dimensions(file_path)
          width, height = size if size
        end

        batch << {
          filename: filename,
          original_filename: filename,
          content_type: content_type,
          file_size: file_size,
          storage_key: storage_key,
          width: width,
          height: height,
          created_at: File.mtime(file_path),
          updated_at: Time.now
        }

        imported += 1

        # Insert in batches of 100
        if batch.size >= 100
          V7CMS::Asset.insert_all(batch)
          batch = []
          puts "  Progress: #{imported} imported, #{skipped} skipped, #{errors} errors"
        end
      rescue => e
        puts "  Error: #{storage_key} - #{e.message}"
        errors += 1
      end
    end

    # Insert remaining batch
    V7CMS::Asset.insert_all(batch) if batch.any?

    puts
    puts "Import complete!"
    puts "  Imported: #{imported}"
    puts "  Skipped: #{skipped}"
    puts "  Errors: #{errors}"
  end

  namespace :images do
    desc 'Make missing sized copies of every uploaded image (FORCE=1 remakes all), then rebuild the static site'
    task :resize do
      require 'v7cms'

      unless V7CMS::ImageVariants.available?
        puts 'ImageMagick is not available; no sized copies were made'
        exit 1
      end

      V7CMS::ImageVariants.sweep_temp_files
      counts = V7CMS::ImageVariants.backfill(force: %w[1 true].include?(ENV['FORCE'].to_s)) do |done, total|
        puts "#{done} of #{total} images" if (done % 25).zero?
      end
      puts "#{counts[:looked_at]} images looked at, #{counts[:made]} copies made, " \
           "#{counts[:skipped]} skipped (ineligible), #{counts[:failed]} failed"
      unless counts[:made].positive?
        puts 'No copies were made, so pages already built keep their current images; ' \
             'run rake v7cms:build to rebuild them if needed'
      end
      abort 'Static build finished with failures' if counts[:made].positive? && !static_build.call
    end
  end

  # A RequestStats built from DATE, DAYS, ACCESS_LOG and the Site URL; shared by
  # v7cms:stats and v7cms:stats:record.
  request_stats_from_env = lambda do
    date = ENV['DATE'].to_s.strip.empty? ? Date.today - 1 : V7CMS::RequestStats.parse_date(ENV.fetch('DATE'))
    days = V7CMS::RequestStats.parse_days(ENV.fetch('DAYS', nil))
    site_url = begin
      V7CMS::Setting.configured_site_url
    rescue StandardError
      ''
    end
    V7CMS::RequestStats.new(date: date, days: days, access_log: ENV.fetch('ACCESS_LOG', nil), site_url: site_url)
  end

  desc 'Print how many requests reached Ruby (DATE=YYYY-MM-DD, DAYS=n, ACCESS_LOG=<file or directory>)'
  task :stats do
    require 'v7cms'

    begin
      puts request_stats_from_env.call.report
    rescue V7CMS::RequestStats::Error => e
      abort "v7cms:stats: #{e.message}"
    end
  end

  namespace :stats do
    desc 'Save the per-day figures of v7cms:stats to log/stats-history.tsv (DATE, DAYS, ACCESS_LOG as for v7cms:stats)'
    task :record do
      require 'v7cms'

      begin
        history = V7CMS::RequestHistory.new(stats: request_stats_from_env.call)
        puts history.record
        puts "History: #{history.path}"
      rescue V7CMS::RequestStats::Error, V7CMS::RequestHistory::Error => e
        abort "v7cms:stats:record: #{e.message}"
      end
    end
  end

  desc 'Clean up expired content versions'
  task :cleanup_versions do
    require 'v7cms'

    deleted = V7CMS::ContentVersion.cleanup_expired!
    puts "Deleted #{deleted} expired content versions"
  end

  desc 'Update CDN URLs in static HTML files from config/cdn_versions.rb'
  task :update_cdn do
    require_relative '../config/cdn_versions'

    gem_public = File.expand_path('../../v7cms/public', __dir__)
    gem_docs = File.expand_path('../../v7cms/docs', __dir__)

    # Map of files to their CDN URL patterns
    replacements = {
      File.join(gem_public, 'admin', 'index.html') => {
        # Alpine.js
        %r{cdn\.jsdelivr\.net/npm/alpinejs@[\w.]+/dist/cdn\.min\.js} =>
          V7CMS.cdn_url(:alpine, :js).sub('https://', ''),
        # Quill JS
        %r{cdn\.quilljs\.com/[\w.]+/quill\.js} =>
          V7CMS.cdn_url(:quill, :js).sub('https://', ''),
        # Quill CSS
        %r{cdn\.quilljs\.com/[\w.]+/quill\.snow\.css} =>
          V7CMS.cdn_url(:quill, :css).sub('https://', ''),
        # Font Awesome
        %r{cdnjs\.cloudflare\.com/ajax/libs/font-awesome/[\w.]+/css/all\.min\.css} =>
          V7CMS.cdn_url(:font_awesome, :css).sub('https://', '')
      },
      File.join(gem_docs, 'api-docs.html') => {
        # Swagger UI CSS
        %r{unpkg\.com/swagger-ui-dist@[\w.]+/swagger-ui\.css} =>
          V7CMS.cdn_url(:swagger_ui, :css).sub('https://', ''),
        # Swagger UI bundle JS
        %r{unpkg\.com/swagger-ui-dist@[\w.]+/swagger-ui-bundle\.js} =>
          V7CMS.cdn_url(:swagger_ui, :js).sub('https://', ''),
        # Swagger UI standalone preset JS
        %r{unpkg\.com/swagger-ui-dist@[\w.]+/swagger-ui-standalone-preset\.js} =>
          V7CMS.cdn_url(:swagger_ui, :js2).sub('https://', '')
      }
    }

    replacements.each do |file_path, patterns|
      unless File.exist?(file_path)
        puts "  Skipped: #{file_path} (not found)"
        next
      end

      content = File.read(file_path)
      updated = 0

      patterns.each do |pattern, replacement|
        if content.gsub!(pattern, replacement)
          updated += 1
        end
      end

      if updated > 0
        File.write(file_path, content)
        puts "  Updated: #{File.basename(file_path)} (#{updated} URLs)"
      else
        puts "  No changes: #{File.basename(file_path)}"
      end
    end

    puts
    puts 'CDN versions:'
    V7CMS::CDN_VERSIONS.each do |name, config|
      puts "  #{name}: #{config[:version]}"
    end
  end
end

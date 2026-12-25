# frozen_string_literal: true

module V7CMS
  class HtaccessGenerator
    # Template is in the gem's templates directory (no leading dot so it's included in gem)
    TEMPLATE_PATH = File.expand_path('../templates/htaccess.template', __dir__).freeze
    PLACEHOLDER = '{{REDIRECTS}}'.freeze
    PREFIXES_PLACEHOLDER = '{{APP_PREFIXES}}'.freeze

    # The first path segments Apache sends to the app. Every other path that is
    # not a file or directory is answered 404 by Apache itself, with the
    # pre-built 404 page. A spec checks that every app route is covered here or
    # listed as served another way.
    APP_PREFIXES = %w[api auth forms upload health feed posts pages].freeze

    def self.generate
      new.generate
    end

    # Output path is in the user's project root
    def output_path
      File.join(V7CMS.project_root, '.htaccess')
    end

    def generate
      template = File.read(TEMPLATE_PATH)
      redirects_block = build_redirects_block
      output = template.gsub(PREFIXES_PLACEHOLDER) { APP_PREFIXES.join('|') }.gsub(PLACEHOLDER) { redirects_block }
      File.write(output_path, output)
      Logger.new(STDOUT).info("HtaccessGenerator: .htaccess regenerated with #{V7CMS::Redirect.count} redirects")
      true
    rescue StandardError => e
      Logger.new(STDOUT).error("HtaccessGenerator failed: #{e.message}")
      false
    end

    private

    def build_redirects_block
      redirects = V7CMS::Redirect.order(:short_path)
      return "# No custom redirects configured" if redirects.empty?

      # "/?" lets "/blog" and "/blog/" both hit the redirect. Rows saved before
      # trailing slashes were normalized may still exist in both forms; keep one.
      redirects.uniq { |r| canonical(r.short_path) }.map do |r|
        "RewriteRule ^#{escape_path(canonical(r.short_path))}/?$ #{r.target_path} [R=301,L]"
      end.join("\n")
    end

    def canonical(path)
      path.sub(%r{/+\z}, '')
    end

    def escape_path(path)
      path.sub(/^\//, '').gsub(/[.?*+^$\[\](){}|\\]/, '\\\\\&')
    end
  end
end

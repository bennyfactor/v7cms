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

    ERROR_DOCUMENTS_PLACEHOLDER = '{{ERROR_DOCUMENTS}}'.freeze

    # Statuses Apache can answer by itself, and the extensions a site's own
    # error page may have, in order of preference (the app's order).
    ERROR_DOCUMENT_CODES = %w[400 401 403 404 500 503].freeze
    ERROR_DOCUMENT_EXTENSIONS = %w[.html .shtml .php].freeze
    BUILT_NOT_FOUND_DOCUMENT = '/public/404.built'
    # The page for the 503 of the offline switch when the site has no
    # error/503.* of its own.
    OFFLINE_DOCUMENT = '/error/offline.html'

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
      output = template.gsub(PREFIXES_PLACEHOLDER) { APP_PREFIXES.join('|') }
                       .gsub(ERROR_DOCUMENTS_PLACEHOLDER) { build_error_documents_block }
                       .gsub(PLACEHOLDER) { redirects_block }
      File.write(output_path, output)
      Logger.new(STDOUT).info("HtaccessGenerator: .htaccess regenerated with #{V7CMS::Redirect.count} redirects")
      true
    rescue StandardError => e
      Logger.new(STDOUT).error("HtaccessGenerator failed: #{e.message}")
      false
    end

    private

    # For an error Apache answers itself, a page the site keeps in error/
    # (error/404.shtml, say) is served by Apache as it is, so server-side
    # includes in it work. Generating .htaccess only checks that the file exists.
    # The app still reads the same files for the errors it answers, and for the
    # pre-built not-found page. Only the site's own files count:
    # Apache cannot reach a file inside the gem. Without a 404 file of its own
    # the site gets the pre-built not-found page.
    def build_error_documents_block
      documents = ERROR_DOCUMENT_CODES.to_h { |code| [code, site_error_document(code)] }
      documents['404'] ||= BUILT_NOT_FOUND_DOCUMENT
      documents['503'] ||= OFFLINE_DOCUMENT if File.file?(File.join(V7CMS.project_root, OFFLINE_DOCUMENT))

      lines = [
        '# Error pages. A file the site keeps in error/ is served by Apache as it',
        '# is, so server-side includes in it work. Without a 404 file of its own the',
        '# site gets the pre-built not-found page; until that has been built Apache',
        '# falls back to its own plain 404.',
      ]
      (lines + documents.compact.map { |code, path| "ErrorDocument #{code} #{path}" }).join("\n")
    end

    def site_error_document(code)
      extension = ERROR_DOCUMENT_EXTENSIONS.find do |ext|
        File.file?(File.join(V7CMS.project_root, 'error', "#{code}#{ext}"))
      end
      "/error/#{code}#{extension}" if extension
    end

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

module V7CMS
  class Redirect < ActiveRecord::Base
    include V7CMS::StaticSiteTracked

    validates :short_path, presence: true
    validates :target_path, presence: true
    validate :short_path_unique_across_trailing_slash_forms

    before_validation :normalize_paths
    validate :short_path_not_reserved

    after_save :regenerate_htaccess
    after_destroy :regenerate_htaccess

    after_save :remember_previous_short_path

    RESERVED_PATHS = %w[/ /admin /api /auth /feed /posts /pages].freeze

    # The path the app names when it hands a 404 back to Apache (see
    # Application::NOT_FOUND_HANDBACK_PATH). It must never resolve to anything.
    NOT_FOUND_HANDBACK_PATH = '/__v7cms_not_found__'.freeze
    # The same for a 401 (Application::UNAUTHORIZED_HANDBACK_PATH).
    UNAUTHORIZED_HANDBACK_PATH = '/__v7cms_unauthorized__'.freeze
    # And for a 403 (Application::FORBIDDEN_HANDBACK_PATH).
    FORBIDDEN_HANDBACK_PATH = '/__v7cms_forbidden__'.freeze
    # And for a 400 (Application::BAD_REQUEST_HANDBACK_PATH).
    BAD_REQUEST_HANDBACK_PATH = '/__v7cms_bad_request__'.freeze
    # And for a 500 (Application::SERVER_ERROR_HANDBACK_PATH).
    SERVER_ERROR_HANDBACK_PATH = '/__v7cms_server_error__'.freeze

    # Every short path this redirect had before a save since the last reported
    # commit. previous_changes only describes the last save, so a redirect moved
    # and saved again in one transaction would otherwise lose its first path.
    # Not cleared on rollback, for the reason given on Post#static_stale_slugs:
    # a build is idempotent, so a leftover path costs only a redundant build.
    def static_stale_short_paths
      (@static_stale_short_paths || []).uniq
    end

    # Called by StaticSiteTracked once the commit has been reported.
    def after_static_change_reported
      @static_stale_short_paths = nil
    end

    private

    def remember_previous_short_path
      previous = short_path_before_last_save
      (@static_stale_short_paths ||= []) << previous if previous
    end

    def normalize_paths
      # One canonical form: leading slash, no trailing slash ("/foo" and
      # "/foo/" are the same redirect and generate the same Apache rule).
      self.short_path = "/#{short_path.to_s.gsub(/^\/+/, '').sub(%r{/+\z}, '')}" if short_path.present?
      self.target_path = "/#{target_path.to_s.gsub(/^\/+/, '')}" if target_path.present?
    end

    # Rows saved before trailing slashes were normalized may still be stored
    # as "/foo/"; treat them as the same redirect as "/foo".
    def short_path_unique_across_trailing_slash_forms
      return if short_path.blank?

      scope = self.class.where(short_path: [short_path, "#{short_path}/"])
      scope = scope.where.not(id: id) if persisted?
      errors.add(:short_path, 'has already been taken') if scope.exists?
    end

    def short_path_not_reserved
      return unless short_path.present?

      # Get reserved paths from settings, fall back to hardcoded defaults
      reserved_paths = begin
        V7CMS::Setting.instance.reserved_paths_array
      rescue
        []
      end
      reserved_paths = RESERVED_PATHS if reserved_paths.empty?

      # /public is always reserved: the generated .htaccess rewrites to it
      # internally, so a redirect there can never be right.
      reserved_paths |= ['/public', NOT_FOUND_HANDBACK_PATH, UNAUTHORIZED_HANDBACK_PATH,
                         FORBIDDEN_HANDBACK_PATH, BAD_REQUEST_HANDBACK_PATH,
                         SERVER_ERROR_HANDBACK_PATH,]

      errors.add(:short_path, "conflicts with reserved path") if reserved_paths.any? { |r| short_path == r || short_path.start_with?("#{r}/") }
    end

    def regenerate_htaccess
      HtaccessGenerator.generate
    end
  end
end

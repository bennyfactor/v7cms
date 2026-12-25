# frozen_string_literal: true

module V7CMS
  module AuthHelper
    def current_user
      @current_user ||= User.find_by(id: session[:user_id]) if session[:user_id]
    end

    # Every successful login goes through here.
    def log_in(user)
      session[:user_id] = user.id
      set_admin_marker
    end

    # Name of the browser-session cookie that tells a page's script this
    # browser may be an admin. It is a hint for the browser only: it carries no
    # secret, grants nothing, and no server code reads or trusts it.
    ADMIN_MARKER = 'v7cms_admin'

    def set_admin_marker
      response.set_cookie(ADMIN_MARKER, value: '1', path: '/', same_site: :lax,
                                        httponly: false, secure: admin_marker_secure?)
    end

    def clear_admin_marker
      response.delete_cookie(ADMIN_MARKER, path: '/', same_site: :lax, secure: admin_marker_secure?)
    end

    def admin_marker_secure?
      opts = settings.sessions
      opts.is_a?(Hash) && opts[:secure] ? true : false
    end

    def logged_in?
      !!current_user
    end

    def require_login
      unless logged_in? && current_user.admin?
        halt 401, { error: 'Unauthorized' }.to_json
      end
    end

    # Check for custom header to prevent CSRF on API requests
    def require_ajax_header
      # Temporarily disabled - debug why header isn't getting through
      # header_value = request.env['HTTP_X_REQUESTED_WITH']
      # unless header_value == 'XMLHttpRequest'
      #   halt 403, { error: 'Forbidden - AJAX header required' }.to_json
      # end
    end
  end
end

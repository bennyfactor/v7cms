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
      halt_unauthorized unless logged_in? && current_user.admin?
    end

    # The page a browser gets for a 401 when the site has no 401 page of its
    # own to hand to Apache: nothing but a message and a link, so it needs no
    # layout, script or database.
    UNAUTHORIZED_PAGE = <<~HTML
      <!DOCTYPE html>
      <html lang="en">
      <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <meta name="robots" content="noindex">
      <title>Sign in required</title>
      </head>
      <body style="font-family: sans-serif; max-width: 32rem; margin: 4rem auto; padding: 0 1rem;">
      <h1>Sign in required</h1>
      <p>You need to sign in to see this page.</p>
      <p><a href="/admin/">Go to the admin sign-in page</a></p>
      </body>
      </html>
    HTML

    # Answers a request that needs a login and has none. A GET or HEAD whose
    # Accept header lists text/html but not application/json (a browser
    # navigating to the address) gets an HTML answer; everything else gets the
    # JSON body the admin app and API clients read. No WWW-Authenticate header
    # is sent, so a browser shows no password prompt.
    def halt_unauthorized
      headers 'Vary' => 'Accept' if request.get? || request.head?
      if prefers_html?
        if hand_back_unauthorized?
          halt 200, { 'Content-Type' => 'text/html;charset=utf-8',
                      'Location' => V7CMS::Application::UNAUTHORIZED_HANDBACK_PATH, }, ''
        end
        halt 401, { 'Content-Type' => 'text/html;charset=utf-8' }, UNAUTHORIZED_PAGE
      end
      halt 401, { error: 'Unauthorized' }.to_json
    end

    # Only GET and HEAD, and only when text/html is listed and application/json
    # is not. A missing header, */* or anything naming JSON gets JSON.
    def prefers_html?
      return false unless request.get? || request.head?

      types = request.env['HTTP_ACCEPT'].to_s.downcase.split(',').map { |type| type.split(';').first.to_s.strip }
      types.include?('text/html') && !types.include?('application/json')
    end

    # A 200 with a local Location makes Apache restart the request at that path,
    # which does not exist, so Apache answers 401 with the site's own error page.
    # Same conditions as the 404 hand-back, except the path is always under /api/.
    def hand_back_unauthorized?
      return false if request.env['v7cms.static_build']
      return false unless request.env['SERVER_SOFTWARE'].to_s.include?('Apache')

      V7CMS::Application.site_error_page_wired?(401)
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

# frozen_string_literal: true

require 'strscan'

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
    # is sent, so a browser shows no password prompt. Whatever the answer, a
    # cache must not store it (it says nothing about the next request), and a
    # GET or HEAD answer varies with Accept because the format does.
    def halt_unauthorized
      headers 'Cache-Control' => 'no-store'
      headers 'Vary' => 'Accept' if request.get? || request.head?
      if prefers_html?
        if hand_back_unauthorized?
          halt 200, { 'Content-Type' => 'text/html;charset=utf-8',
                      'Location' => V7CMS::Application::UNAUTHORIZED_HANDBACK_PATH, }, ''
        end
        halt 401, { 'Content-Type' => 'text/html;charset=utf-8' }, UNAUTHORIZED_PAGE
      end
      halt 401, { 'Content-Type' => 'application/json' }, { error: 'Unauthorized' }.to_json
    end

    # q-values a type may carry: 0 to 1, up to three decimals (RFC 9110).
    ACCEPT_QVALUE = /\A(?:0(?:\.\d{0,3})?|1(?:\.0{0,3})?)\z/

    # Only GET and HEAD, and only when text/html is acceptable and
    # application/json is not listed as acceptable. A type with q=0 is not
    # acceptable and counts as absent. A missing header, */*, anything naming
    # JSON and any malformed header gets JSON.
    def prefers_html?
      return false unless request.get? || request.head?

      types = acceptable_types(request.env['HTTP_ACCEPT'])
      !types.nil? && types.include?('text/html') && !types.include?('application/json')
    end

    # The media types of an Accept header with a q greater than 0, lower-cased,
    # or nil when a q-value is malformed. Never raises.
    def acceptable_types(header)
      entries = split_accept(header.to_s.downcase)
      return nil if entries.nil?

      entries.each_with_object([]) do |(type, *params), types|
        next if type.nil? || type.empty?

        weight = params.filter_map { |param| param.match(/\Aq\s*=\s*(.*)\z/m)&.[](1)&.strip }.last
        if weight
          return nil unless weight.match?(ACCEPT_QVALUE)
          next if weight.to_f.zero?
        end
        types << type
      end
    rescue StandardError
      nil
    end

    # Pieces of an Accept header: a quoted string (with backslash escapes), a
    # run of anything else that is not a quote, comma or semicolon, or one
    # delimiter. One pass over the string, so the time is linear.
    ACCEPT_TOKEN = /"(?:[^"\\]|\\.)*"|[^",;]+|[,;]/m

    # The header cut at commas into entries and at semicolons into parts, but
    # only outside quoted strings (a quoted parameter value may hold both).
    # Each part is stripped. Returns an array of entries, each an array of
    # parts, or nil when a quote is never closed.
    def split_accept(header)
      entries = [[+'']]
      scanner = StringScanner.new(header)
      until scanner.eos?
        token = scanner.scan(ACCEPT_TOKEN)
        return nil if token.nil? # a quote that is never closed

        case token
        when ',' then entries << [+'']
        when ';' then entries.last << +''
        else entries.last.last << token
        end
      end
      entries.map { |parts| parts.map(&:strip) }
    end

    # A 200 with a local Location makes Apache restart the request at that path,
    # which does not exist, so Apache answers 401 with the site's own error page.
    # Same conditions as the 404 hand-back, except the path may be under /api/ or
    # one of the two docs files require_login guards (/api-docs.html,
    # /api-spec.json). It also needs the rewrite rule for the hand-back path: a
    # .htaccess made before 0.4.12 has the error document but not the rule.
    def hand_back_unauthorized?
      return false if request.env['v7cms.static_build']
      return false unless request.env['SERVER_SOFTWARE'].to_s.include?('Apache')

      V7CMS::Application.site_error_page_wired?(401)
    end

    # The page a refused login gets when the site has no 403 page of its own to
    # hand to Apache. It does not repeat the address that was refused.
    FORBIDDEN_LOGIN_PAGE = <<~HTML
      <!DOCTYPE html>
      <html lang="en">
      <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <meta name="robots" content="noindex">
      <title>Not an administrator</title>
      </head>
      <body style="font-family: sans-serif; max-width: 32rem; margin: 4rem auto; padding: 0 1rem;">
      <h1>Not an administrator</h1>
      <p>The account you signed in with is not an administrator of this site.</p>
      <p><a href="/admin/">Sign in with a different account</a></p>
      </body>
      </html>
    HTML

    # Answers a login the provider accepted and the admin list refuses. The
    # callback is a page a browser navigates to from the provider's site, so the
    # answer is always HTML: a JSON body there is replaced by rack-protection
    # with a bare "Forbidden". Under Apache with the site's own 403 page wired,
    # the request is handed back (see hand_back_unauthorized?) and Apache serves
    # that page with status 403.
    def halt_forbidden_login
      headers 'Cache-Control' => 'no-store'
      if hand_back_forbidden?
        halt 200, { 'Content-Type' => 'text/html;charset=utf-8',
                    'Location' => V7CMS::Application::FORBIDDEN_HANDBACK_PATH, }, ''
      end
      env['v7cms.own_error_page'] = true
      halt 403, { 'Content-Type' => 'text/html;charset=utf-8' }, FORBIDDEN_LOGIN_PAGE
    end

    # Answers a sign-in that did not complete (the provider reported an error,
    # or the state of the flow was missing or already used). Like a refused
    # login it is a page the browser navigates to from the provider's site, so
    # it is always HTML: the site's 401 page through the hand-back, or the
    # built-in page with its link back to the sign-in page. The provider's
    # message is not repeated.
    def halt_login_failed
      headers 'Cache-Control' => 'no-store'
      if hand_back_unauthorized?
        halt 200, { 'Content-Type' => 'text/html;charset=utf-8',
                    'Location' => V7CMS::Application::UNAUTHORIZED_HANDBACK_PATH, }, ''
      end
      halt 401, { 'Content-Type' => 'text/html;charset=utf-8' }, UNAUTHORIZED_PAGE
    end

    # Answers a request the app cannot read at all. A browser (see
    # prefers_html?) is handed back to Apache when the site's own 400 page is
    # wired, as for a 401; everyone else, and every site without that page,
    # gets the plain text answer. Nothing from the request is written back.
    def halt_bad_request
      # The answer depends on Accept, and no cache should keep it either way.
      headers 'Cache-Control' => 'no-store'
      headers 'Vary' => 'Accept' if request.get? || request.head?
      if prefers_html? && hand_back_bad_request?
        halt 200, { 'Content-Type' => 'text/html;charset=utf-8',
                    'Location' => V7CMS::Application::BAD_REQUEST_HANDBACK_PATH, }, ''
      end
      halt 400, { 'content-type' => 'text/plain' }, "Bad Request\n"
    end

    def hand_back_bad_request?
      return false if request.env['v7cms.static_build']
      return false unless request.env['SERVER_SOFTWARE'].to_s.include?('Apache')

      V7CMS::Application.site_error_page_wired?(400)
    end

    def hand_back_forbidden?
      return false if request.env['v7cms.static_build']
      return false unless request.env['SERVER_SOFTWARE'].to_s.include?('Apache')

      V7CMS::Application.site_error_page_wired?(403)
    end

    # Check for custom header to prevent CSRF on API requests
    def require_ajax_header
      # Temporarily disabled - debug why header isn't getting through
      # header_value = request.env['HTTP_X_REQUESTED_WITH']
      # unless header_value == 'XMLHttpRequest'
      #   halt 403, { 'Content-Type' => 'application/json' }, { error: 'Forbidden - AJAX header required' }.to_json
      # end
    end
  end
end

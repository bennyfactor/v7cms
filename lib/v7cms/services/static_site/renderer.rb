# frozen_string_literal: true

require 'rack/mock'

module V7CMS
  module StaticSite
    # Renders a public path by calling the application in-process, the way an
    # anonymous visitor would see it. Application.new! is the bare app without
    # the middleware stack: no session, no rate limiting, no CSRF checks.
    module Renderer
      Result = Struct.new(:status, :body, :content_type) do
        def ok?
          status == 200
        end
      end

      module_function

      def render(path)
        env = Rack::MockRequest.env_for(encode_path(path), 'rack.session' => {}, 'v7cms.static_build' => true)
        status, headers, body = V7CMS::Application.new!.call(env)

        content = +''
        body.each { |chunk| content << chunk }
        body.close if body.respond_to?(:close)

        Result.new(status.to_i, content, headers['content-type'] || headers['Content-Type'])
      end

      # Rack::MockRequest.env_for parses its argument as a URI, so a path with
      # a non-ASCII character or a bracket would raise. Encode each segment the
      # way a browser does (everything except A-Z a-z 0-9 _ . - ~) and keep the
      # separators. env_for copies the path into PATH_INFO as given, in Rack 2
      # and Rack 3 alike, so the app sees the same encoded path it sees from a
      # real request.
      def encode_path(path)
        path.split('/', -1).map { |segment| ERB::Util.url_encode(segment) }.join('/')
      end
    end
  end
end

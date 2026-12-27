# frozen_string_literal: true

# A FastCGI handler for Rack, so v7cms does not depend on one Rack ships.
#
# Derived from Rack::Handler::FastCGI in Rack 2.2 (MIT licence, Copyright (C)
# 2007-2021 Leah Neukirchen; the licence text is in LICENSE-rack.txt). Rack 3
# removed that handler (rack/rack#1658). The response-header handling follows
# rack/rackup pull requests #41 (header values may be arrays) and #42 (headers
# whose key starts with "rack." are internal to Rack and are not sent).
#
# The fcgi gem is only required when run is called.

require 'rack'

module V7CMS
  module FastCGI
    # How many backtrace lines are written to the error stream.
    BACKTRACE_LINES = 5

    # What the handler hands the app as rack.input's source. FCGI::Stream#read
    # takes one argument, but Rack::RewindableInput calls read(length, buffer),
    # so this adds the buffer argument without patching FCGI::Stream.
    class Input
      def initialize(stream)
        @stream = stream
      end

      def read(length = nil, buffer = nil)
        data = length ? @stream.read(length) : @stream.read
        buffer&.replace(data.to_s)
        data
      end
    end

    # What a streaming body (one that responds to call, not each) writes to.
    # Closing it does not close the FastCGI stream, which finish ends.
    class Stream
      def initialize(out)
        @out = out
        @closed = false
      end

      def write(*parts)
        parts.sum do |part|
          text = part.to_s
          @out.print(text)
          text.bytesize
        end
      end

      def <<(part)
        write(part)
        self
      end

      def flush
        @out.flush
        self
      end

      def close
        @closed = true
      end

      def closed?
        @closed
      end
    end

    class << self
      def run(app)
        require 'fcgi'
        FCGI.each { |request| serve(request, app) }
      end

      # Rack 2's Builder.parse_file returns [app, options]; Rack 3's returns the app.
      def app_from(parse_result)
        parse_result.is_a?(Array) ? parse_result.first : parse_result
      end

      def serve(request, app)
        env = request.env
        rack_input = Rack::RewindableInput.new(Input.new(request.in))
        build_env(env, request, rack_input)
        respond(request, app, env)
      ensure
        rack_input&.close
        request.finish
      end

      private

      def rack2?
        Gem::Version.new(Rack.release) < Gem::Version.new('3')
      end

      def build_env(env, request, rack_input)
        env.delete('HTTP_CONTENT_LENGTH')
        env['SCRIPT_NAME'] = '' if env['SCRIPT_NAME'] == '/'
        env.update('rack.input' => rack_input, 'rack.errors' => request.err,
                   'rack.url_scheme' => %w[yes on 1].include?(env['HTTPS']) ? 'https' : 'http')
        add_rack2_keys(env) if rack2?
        env['QUERY_STRING'] ||= ''
        env['REQUEST_PATH'] ||= '/'
        env.delete('CONTENT_TYPE') if env['CONTENT_TYPE'] == ''
        env.delete('CONTENT_LENGTH') if env['CONTENT_LENGTH'] == ''
      end

      def add_rack2_keys(env)
        env.update('rack.version' => Rack::VERSION, 'rack.multithread' => false,
                   'rack.multiprocess' => true, 'rack.run_once' => false)
        env['HTTP_VERSION'] ||= env['SERVER_PROTOCOL']
      end

      # An error never escapes, except an interrupt, a signal or an exit.
      def respond(request, app, env)
        body = nil
        started = false
        status, headers, body = app.call(env)
        started = true
        send_headers(request.out, status, headers)
        send_body(request.out, body)
      rescue Exception => e # rubocop:disable Lint/RescueException
        raise if e.is_a?(SignalException) || e.is_a?(SystemExit)

        report(request, e, started)
      ensure
        body.close if body.respond_to?(:close)
      end

      def send_headers(out, status, headers)
        out.print "Status: #{status}\r\n"
        headers.each do |key, values|
          next if key.to_s.start_with?('rack.')

          Array(values).each do |value|
            value.to_s.split("\n").each { |line| out.print "#{key}: #{line}\r\n" }
          end
        end
        out.print "\r\n"
        out.flush
      end

      def send_body(out, body)
        if body.respond_to?(:each)
          body.each do |part|
            out.print part.to_s
            out.flush
          end
        elsif body.respond_to?(:call)
          body.call(Stream.new(out))
          out.flush
        end
      end

      def report(request, error, started)
        log_error(request, error)
        return if started

        request.out.print "Status: 500\r\nContent-Type: text/plain\r\n\r\nInternal Server Error"
        request.out.flush
      rescue StandardError
        nil # the client has gone; nothing more can be done
      end

      def log_error(request, error)
        lines = Array(error.backtrace).first(BACKTRACE_LINES)
        request.err.puts("[v7cms fastcgi] #{error.class}: #{error.message}", *lines)
      rescue StandardError
        nil
      end
    end
  end
end

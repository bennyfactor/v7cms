# frozen_string_literal: true

# A FastCGI handler for Rack, so v7cms does not depend on one Rack ships.
#
# Derived from Rack::Handler::FastCGI in Rack 2.2 (MIT licence, Copyright (C)
# 2007-2019 Leah Neukirchen; the licence text is in LICENSE-rack.txt). Rack 3
# removed that handler (rack/rack#1658). The response-header handling follows
# rack/rackup pull requests #41 (header values may be arrays) and #42 (headers
# whose key starts with "rack." are internal to Rack and are not sent).
#
# The fcgi gem is only required when run is called.

require 'rack'
require 'stringio'

module V7CMS
  module FastCGI
    # How many backtrace lines are written to the error stream.
    BACKTRACE_LINES = 5

    # A header name is an HTTP token (RFC 9110): one or more ASCII letters,
    # digits and ! # $ % & ' * + - . ^ _ ` | ~, nothing else.
    TOKEN = /\A[!#$%&'*+\-.^_`|~0-9A-Za-z]+\z/n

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

    # What a streaming body (one that responds to call, not each) writes to. It
    # behaves like an IO: after close_write (or close) writes raise IOError, and
    # after close_read (or close) so does read. Closing it does not close the
    # FastCGI stream, which finish ends. Writes go to the response; reads come
    # from the request body (the app's rack.input), which the handler closes
    # itself, so closing the stream never closes the input.
    class Stream
      def initialize(out, input = nil)
        @out = out
        @input = input || StringIO.new
        @read_closed = false
        @write_closed = false
      end

      # Like IO#read: the rest as a String ("" at the end) with no length; up to
      # length bytes (nil at the end, "" for 0) with one; the buffer, when given,
      # is filled and returned (emptied at the end).
      def read(length = nil, buffer = nil)
        raise IOError, 'closed stream' if @read_closed

        buffer ? @input.read(length, buffer) : @input.read(length)
      end

      def write(*parts)
        check_writable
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
        check_writable
        @out.flush
        self
      end

      def close_read
        @read_closed = true
        nil
      end

      def close_write
        flush unless @write_closed
        @write_closed = true
        nil
      end

      def close
        close_write
        close_read
      end

      def closed?
        @read_closed && @write_closed
      end

      private

      def check_writable
        raise IOError, 'closed stream' if @write_closed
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

      # Never raises, except for an interrupt, a signal, an exit or running out of
      # memory. The request is finished whatever happens.
      def serve(request, app)
        state = { started: false, input: nil, body: nil }
        respond(request, app, state)
      ensure
        cleanup(request, state[:input])
      end

      private

      def rack2?
        return @rack2 if defined?(@rack2)

        @rack2 = Rack.release.split('.').first.to_i < 3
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

      # Builds the environment, calls the app and writes the response. An error
      # never escapes, except an interrupt, a signal, an exit or NoMemoryError.
      def respond(request, app, state)
        env = request.env
        # Rack::RewindableInput copies the whole request body to a temporary
        # file on the first read. That is deliberate: Rack 2 requires
        # rack.input to be rewindable, and it is what Rack's own handler did.
        # So a streaming body cannot answer part of a request before the rest
        # of it has arrived; this handler does not offer that. (Apache's
        # mod_fcgid, which this handler is for, spools the request body itself
        # before it hands the request over, so nothing is lost there.)
        state[:input] = Rack::RewindableInput.new(Input.new(request.in))
        build_env(env, request, state[:input])
        status, headers, state[:body] = app.call(env)
        write_response(request.out, header_block(status, headers), state)
      rescue Exception => e # rubocop:disable Lint/RescueException
        survive(request, e)
        report(request, state[:started])
      ensure
        close_quietly(request, state[:body])
      end

      # The one rule for every rescue in the handler: the error is logged, and
      # only an interrupt, a signal, an exit or running out of memory is raised
      # again. Anything else, a ScriptError included, must not end the process.
      def survive(request, error)
        log_error(request, error)
        raise error if fatal?(error)
      end

      def fatal?(error)
        error.is_a?(SignalException) || error.is_a?(SystemExit) || error.is_a?(NoMemoryError)
      end

      # The header block is complete before this is called; from the print on,
      # a failure can no longer be answered with a 500.
      def write_response(out, block, state)
        state[:started] = true
        out.print(block)
        out.flush
        send_body(out, state[:body], state[:input])
      end

      def close_quietly(request, thing)
        thing.close if thing.respond_to?(:close)
      rescue Exception => e # rubocop:disable Lint/RescueException
        survive(request, e)
      end

      # The input is closed, and the request finished, whatever happened before.
      def cleanup(request, input)
        close_quietly(request, input)
      ensure
        finish_quietly(request)
      end

      def finish_quietly(request)
        request.finish
      rescue Exception => e # rubocop:disable Lint/RescueException
        survive(request, e) # the client has gone
      end

      # The whole header block, so a failure while making it writes nothing.
      def header_block(status, headers)
        block = String.new("Status: #{clean(status.to_s)}\r\n", encoding: Encoding::BINARY)
        headers.each do |key, values|
          key = key.to_s
          next if key.start_with?('rack.') || !valid_key?(key)

          Array(values).each do |value|
            lines(value).each { |line| block << key.b << ': ' << clean(line) << "\r\n" }
          end
        end
        block << "\r\n"
      end

      # One entry per line of a value, an empty value being one empty line. A
      # final line break ends the last line, it does not start another.
      def lines(value)
        parts = value.to_s.b.split(/\r?\n/, -1)
        return [''.b] if parts.empty?

        parts.pop if parts.length > 1 && parts.last.empty?
        parts
      end

      def valid_key?(key)
        key.b.match?(TOKEN)
      end

      # Without control characters (a tab stays), so a value cannot end its line.
      def clean(text)
        text.b.delete("\x00-\x08\x0a-\x1f\x7f")
      end

      def send_body(out, body, input)
        if body.respond_to?(:each)
          body.each do |part|
            out.print part.to_s
            out.flush
          end
        elsif body.respond_to?(:call)
          body.call(Stream.new(out, input))
          out.flush
        end
      end

      def report(request, started)
        return if started

        request.out.print "Status: 500\r\nContent-Type: text/plain\r\n\r\nInternal Server Error"
        request.out.flush
      rescue Exception => e # rubocop:disable Lint/RescueException
        raise e if fatal?(e)
        # the client has gone; nothing more can be done
      end

      def log_error(request, error)
        lines = Array(error.backtrace).first(BACKTRACE_LINES)
        request.err.puts("[v7cms fastcgi] #{error.class}: #{error.message}", *lines)
      rescue Exception => e # rubocop:disable Lint/RescueException
        raise e if fatal?(e) # a broken error stream is not worth ending the process for
      end
    end
  end
end

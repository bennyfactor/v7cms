# frozen_string_literal: true

require 'spec_helper'
require 'stringio'
require 'json'
require 'digest'
require 'open3'

RSpec.describe V7CMS::FastCGI do
  let(:rack2) { Gem::Version.new(Rack.release) < Gem::Version.new('3') }

  # What the fcgi gem hands the block: env, in, out, err and finish.
  let(:fake_request) do
    Struct.new(:env, :in, :out, :err, :finished) do
      def finish
        self.finished = (finished || 0) + 1
      end
    end
  end

  # An input that, like FCGI::Stream, reads only with a single argument.
  let(:one_arg_stream) do
    Class.new do
      def initialize(data)
        @io = StringIO.new(data)
      end

      def read(length = nil)
        length ? @io.read(length) : @io.read
      end
    end
  end

  def build_request(env: {}, body: '')
    base = { 'REQUEST_METHOD' => 'GET', 'SCRIPT_NAME' => '', 'PATH_INFO' => '/' }
    fake_request.new(base.merge(env), StringIO.new(body), StringIO.new, StringIO.new, nil)
  end

  def serve(app, request = build_request)
    described_class.serve(request, app)
    request.out.string
  end

  def internal_error
    "Status: 500\r\nContent-Type: text/plain\r\n\r\nInternal Server Error"
  end

  def ok_app(headers = {}, body = ['hi'])
    ->(_env) { [200, headers, body] }
  end

  describe 'the environment' do
    def env_for(**)
      seen = nil
      request = build_request(**)
      serve(lambda { |env|
        seen = env
        [200, {}, []]
      }, request)
      seen
    end

    it 'deletes HTTP_CONTENT_LENGTH' do
      expect(env_for(env: { 'HTTP_CONTENT_LENGTH' => '5' })).not_to include('HTTP_CONTENT_LENGTH')
    end

    it 'turns a SCRIPT_NAME of / into an empty string' do
      expect(env_for(env: { 'SCRIPT_NAME' => '/' })['SCRIPT_NAME']).to eq('')
    end

    it 'keeps another SCRIPT_NAME' do
      expect(env_for(env: { 'SCRIPT_NAME' => '/index.fcgi' })['SCRIPT_NAME']).to eq('/index.fcgi')
    end

    it 'gives the app a rewindable rack.input and the request error stream' do
      request = build_request
      seen = nil
      serve(lambda { |env|
        seen = env
        [200, {}, []]
      }, request)

      expect(seen['rack.input']).to respond_to(:rewind)
      expect(seen['rack.errors']).to equal(request.err)
    end

    it 'sets rack.url_scheme to https for yes, on and 1, else http' do
      %w[yes on 1].each { |value| expect(env_for(env: { 'HTTPS' => value })['rack.url_scheme']).to eq('https') }
      ['off', '', 'no'].each { |value| expect(env_for(env: { 'HTTPS' => value })['rack.url_scheme']).to eq('http') }
      expect(env_for['rack.url_scheme']).to eq('http')
    end

    it 'defaults QUERY_STRING to an empty string and REQUEST_PATH to /' do
      env = env_for

      expect(env).to include('QUERY_STRING' => '', 'REQUEST_PATH' => '/')
    end

    it 'keeps a QUERY_STRING and REQUEST_PATH that are present' do
      env = env_for(env: { 'QUERY_STRING' => 'a=1', 'REQUEST_PATH' => '/x' })

      expect(env).to include('QUERY_STRING' => 'a=1', 'REQUEST_PATH' => '/x')
    end

    it 'deletes an empty CONTENT_TYPE and CONTENT_LENGTH but keeps filled ones' do
      expect(env_for(env: { 'CONTENT_TYPE' => '', 'CONTENT_LENGTH' => '' })).not_to include('CONTENT_TYPE', 'CONTENT_LENGTH')
      expect(env_for(env: { 'CONTENT_TYPE' => 'text/plain', 'CONTENT_LENGTH' => '3' }))
        .to include('CONTENT_TYPE' => 'text/plain', 'CONTENT_LENGTH' => '3')
    end

    it 'sets the Rack 2 keys on Rack 2 only' do
      env = env_for(env: { 'SERVER_PROTOCOL' => 'HTTP/1.1' })
      keys = %w[rack.version rack.multithread rack.multiprocess rack.run_once HTTP_VERSION]

      if rack2
        expect(env).to include('rack.multithread' => false, 'rack.multiprocess' => true,
                               'rack.run_once' => false, 'HTTP_VERSION' => 'HTTP/1.1')
        expect(env['rack.version']).to eq(Rack::VERSION)
      else
        expect(env.keys & keys).to be_empty
      end
    end
  end

  describe 'the request body' do
    def read_in_app(request)
      results = {}
      serve(lambda { |env|
        input = env['rack.input']
        buffer = +''
        results[:chunk] = input.read(3, buffer)
        results[:buffer] = buffer.dup
        input.rewind
        results[:all] = input.read
        input.rewind
        results[:again] = input.read
        [200, {}, []]
      }, request)
      results
    end

    it 'can be read with read(n, buffer) and after rewind' do
      results = read_in_app(build_request(body: 'hello world'))

      expect(results).to include(chunk: 'hel', buffer: 'hel', all: 'hello world', again: 'hello world')
    end

    it 'works when the underlying stream only accepts a single argument to read' do
      request = build_request
      request.in = one_arg_stream.new('hello world')

      expect(read_in_app(request)).to include(chunk: 'hel', buffer: 'hel', all: 'hello world')
    end

    it 'closes the rewindable input afterwards' do
      input = nil
      serve(lambda { |env|
        input = env['rack.input']
        input.read
        [200, {}, []]
      })

      expect(input.instance_variable_get(:@rewindable_io)).to be_nil
    end
  end

  describe 'the response' do
    it 'writes the status line, a header, a blank line and the body' do
      out = serve(ok_app({ 'content-type' => 'text/plain' }, %w[a b]))

      expect(out).to eq("Status: 200\r\ncontent-type: text/plain\r\n\r\nab")
    end

    it 'writes a newline-joined header value as separate lines' do
      out = serve(ok_app({ 'vary' => "accept\norigin" }))

      expect(out).to include("vary: accept\r\nvary: origin\r\n")
    end

    it 'writes an array header value as separate lines' do
      out = serve(ok_app({ 'vary' => "accept\norigin", 'set-cookie' => ['session=one', 'session=two'] }))

      expect(out).to include("vary: accept\r\nvary: origin\r\n", "set-cookie: session=one\r\nset-cookie: session=two\r\n")
    end

    it 'skips headers whose key starts with rack.' do
      out = serve(ok_app({ 'rack.hijack' => 'x', 'x-ok' => 'y' }))

      expect(out).to include('x-ok: y')
      expect(out).not_to include('rack.hijack')
    end

    it 'does not crash on a header value or body part that is not a String' do
      out = serve(ok_app({ 'content-length' => 3 }, [1, :two, nil]))

      expect(out).to include("content-length: 3\r\n").and end_with("\r\n\r\n1two")
    end

    it 'writes a body that only responds to call, through a stream' do
      body = Class.new do
        def call(stream)
          stream.write('one ')
          stream << 'two '
          stream.flush
          stream.write(stream.closed? ? 'closed' : 'open')
          stream.close
        end
      end.new

      expect(serve(ok_app({}, body))).to end_with("\r\n\r\none two open")
    end

    describe 'the stream a streaming body writes to' do
      def stream_for(request = build_request, input: StringIO.new)
        described_class::Stream.new(request.out, input)
      end

      it 'responds to every method the Rack SPEC lists' do
        expect(stream_for).to respond_to(:read, :write, :<<, :flush, :close, :close_read, :close_write, :closed?)
      end

      describe '#read' do
        let(:input) { Rack::RewindableInput.new(StringIO.new('hello world')) }
        let(:stream) { stream_for(input: input) }

        it 'returns the rest of the input as a String with no length' do
          expect(stream.read).to eq('hello world')
          expect(stream.read).to eq('')
        end

        it 'returns up to n bytes, nil at the end, and an empty String for read(0)' do
          expect(stream.read(0)).to eq('')
          expect(stream.read(5)).to eq('hello')
          expect(stream.read(100)).to eq(' world')
          expect(stream.read(5)).to be_nil
          expect(stream.read(0)).to eq('')
        end

        it 'fills and returns the buffer for read(n, buffer)' do
          buffer = +'old'

          expect(stream.read(5, buffer)).to equal(buffer)
          expect(buffer).to eq('hello')
        end

        it 'empties the buffer and returns nil for read(n, buffer) at the end' do
          stream.read
          buffer = +'old'

          expect(stream.read(5, buffer)).to be_nil
          expect(buffer).to eq('')
        end

        it 'fills and returns the buffer for read(nil, buffer), emptying it at the end' do
          buffer = +'old'

          expect(stream.read(nil, buffer)).to equal(buffer)
          expect(buffer).to eq('hello world')
          expect(stream.read(nil, buffer)).to equal(buffer)
          expect(buffer).to eq('')
        end

        it 'reads from the object the app was given as rack.input' do
          seen = nil
          body = lambda { |s|
            seen = s.read
          }
          serve(ok_app({}, body), build_request(env: { 'REQUEST_METHOD' => 'POST' }, body: 'posted'))

          expect(seen).to eq('posted')
        end

        it 'reads an empty String from a stream without an input' do
          bare = described_class::Stream.new(StringIO.new)

          expect(bare.read).to eq('')
          expect(bare.read(3)).to be_nil
        end

        it 'raises IOError after close_read, and after close' do
          stream.close_read
          expect { stream.read }.to raise_error(IOError, 'closed stream')
          expect { stream_for(input: input).tap(&:close).read(1) }.to raise_error(IOError, 'closed stream')
        end

        it 'does not close the input when close_read or close is called' do
          stream.close_read
          stream.close

          expect(input.read).to eq('hello world')
        end
      end

      it 'echoes the POST body a streaming body reads from its stream' do
        body = lambda { |s|
          s.write('you sent: ')
          while (chunk = s.read(4))
            s.write(chunk)
          end
        }
        request = build_request(env: { 'REQUEST_METHOD' => 'POST', 'CONTENT_LENGTH' => '12' }, body: 'name=Ben+Lamb')

        expect(serve(ok_app({}, body), request)).to end_with("\r\n\r\nyou sent: name=Ben+Lamb")
      end

      it 'leaves the handler\'s input open for the handler to close when the body closes the stream' do
        rewindable = Rack::RewindableInput.new(StringIO.new('x'))
        allow(Rack::RewindableInput).to receive(:new).and_return(rewindable)
        closes = 0
        allow(rewindable).to receive(:close).and_wrap_original do |close|
          closes += 1
          close.call
        end
        closes_after_stream_close = nil
        body = lambda { |s|
          s.read
          s.close
          closes_after_stream_close = closes
        }

        serve(ok_app({}, body), build_request(body: 'x'))

        expect(closes_after_stream_close).to eq(0)
        expect(closes).to eq(1)
      end

      it 'close_read closes only the read side' do
        request = build_request
        stream = stream_for(request)
        stream.close_read

        expect(stream).not_to be_closed
        expect(stream.write('x')).to eq(1)
        expect(request.out.string).to eq('x')
      end

      it 'close_write flushes, closes the write side and leaves the read side' do
        request = build_request
        stream = stream_for(request)
        expect(request.out).to receive(:flush).and_call_original
        stream.close_write

        expect(stream).not_to be_closed
        expect(stream.read).to eq('')
        expect { stream.write('x') }.to raise_error(IOError, 'closed stream')
      end

      it 'is closed once both sides are, in either order, and closing twice is harmless' do
        stream = stream_for
        stream.close_write
        stream.close_read
        stream.close

        expect(stream).to be_closed
        other = stream_for
        other.close
        other.close
        expect(other).to be_closed
      end

      it 'raises IOError from write, <<, flush and read once the stream is closed' do
        stream = stream_for
        stream.close

        expect { stream.write('x') }.to raise_error(IOError, 'closed stream')
        expect { stream << 'x' }.to raise_error(IOError, 'closed stream')
        expect { stream.flush }.to raise_error(IOError, 'closed stream')
        expect { stream.read }.to raise_error(IOError, 'closed stream')
      end

      it 'does not close the underlying out stream, and finish still ends the response' do
        request = build_request
        serve(ok_app({}, :close.to_proc), request)

        expect(request.out).not_to be_closed
        expect(request.finished).to eq(1)
      end

      it 'logs a body that writes after closing, keeps what was sent and survives' do
        body = lambda { |stream|
          stream.write('before ')
          stream.close
          stream.write('after')
        }
        request = build_request
        out = nil

        expect { out = serve(ok_app({}, body), request) }.not_to raise_error
        expect(out).to start_with("Status: 200\r\n").and end_with('before ')
        expect(request.err.string).to include('IOError', 'closed stream')
        expect(request.finished).to eq(1)
      end
    end

    it 'does not let the body close the underlying out stream' do
      request = build_request
      body = :close.to_proc
      serve(ok_app({}, body), request)

      expect(request.out).not_to be_closed
    end

    it 'closes the body' do
      closed = false
      body = Class.new do
        define_method(:each) { |&block| block.call('x') }
        define_method(:close) { closed = true }
      end.new
      serve(ok_app({}, body))

      expect(closed).to be(true)
    end

    it 'calls finish exactly once' do
      request = build_request
      serve(ok_app, request)

      expect(request.finished).to eq(1)
    end
  end

  describe 'failures' do
    it 'answers 500, logs the exception and still serves the next request' do
      request = build_request
      out = serve(->(_env) { raise ArgumentError, 'boom' }, request)

      expect(out).to start_with("Status: 500\r\n").and include('Internal Server Error')
      expect(request.err.string).to include('ArgumentError', 'boom')
      expect(request.finished).to eq(1)
      expect(serve(ok_app)).to start_with("Status: 200\r\n")
    end

    it 'does not raise out of serve when the body fails midway, and logs it' do
      body = Class.new do
        def each
          yield 'first'
          raise 'midway'
        end
      end.new
      request = build_request
      out = nil

      expect { out = serve(ok_app({}, body), request) }.not_to raise_error
      expect(out).to start_with("Status: 200\r\n").and end_with('first')
      expect(request.err.string).to include('RuntimeError', 'midway')
      expect(request.finished).to eq(1)
    end

    it 'closes the body even when it fails' do
      closed = false
      body = Class.new do
        define_method(:each) { |&_block| raise 'x' }
        define_method(:close) { closed = true }
      end.new
      serve(ok_app({}, body))

      expect(closed).to be(true)
    end

    [NotImplementedError, LoadError].each do |error_class|
      it "logs a body whose close raises #{error_class}, and does not raise" do
        body = Class.new do
          define_method(:each) { |&block| block.call('x') }
          define_method(:close) { raise error_class, 'no close' }
        end.new
        request = build_request

        expect { serve(ok_app({}, body), request) }.not_to raise_error
        expect(request.err.string).to include(error_class.name, 'no close')
        expect(request.finished).to eq(1)
      end
    end

    it 'does not swallow an Interrupt from the body close, and still finishes the request' do
      body = Class.new do
        define_method(:each) { |&block| block.call('x') }
        define_method(:close) { raise Interrupt }
      end.new
      request = build_request

      expect { serve(ok_app({}, body), request) }.to raise_error(Interrupt)
      expect(request.finished).to eq(1)
    end

    it 'logs a ScriptError from finish and does not raise' do
      request = build_request
      allow(request).to receive(:finish).and_raise(NotImplementedError, 'gone')

      expect { serve(ok_app, request) }.not_to raise_error
      expect(request.err.string).to include('NotImplementedError', 'gone')
    end

    it 'does not swallow Interrupt, but still finishes the request' do
      request = build_request

      expect { serve(->(_env) { raise Interrupt }, request) }.to raise_error(Interrupt)
      expect(request.finished).to eq(1)
    end

    it 'does not swallow SystemExit or SignalException' do
      expect { serve(->(_env) { exit 3 }) }.to raise_error(SystemExit)
      expect { serve(->(_env) { raise SignalException, 'TERM' }) }.to raise_error(SignalException)
    end

    it 'survives a broken error stream' do
      request = build_request
      request.err = Object.new

      expect { serve(->(_env) { raise 'boom' }, request) }.not_to raise_error
      expect(request.finished).to eq(1)
    end
  end

  describe 'the real application' do
    def serve_real(env)
      request = build_request(env: env)
      out = serve(app, request)
      head, body = out.split("\r\n\r\n", 2)
      [head, body]
    end

    it 'answers GET /health with 200 and JSON' do
      head, body = serve_real('PATH_INFO' => '/health', 'REQUEST_PATH' => '/health')

      expect(head).to start_with('Status: 200')
      expect { JSON.parse(body) }.not_to raise_error
    end

    it 'answers GET /health under SCRIPT_NAME=/index.fcgi' do
      head, body = serve_real('SCRIPT_NAME' => '/index.fcgi', 'PATH_INFO' => '/health')

      expect(head).to start_with('Status: 200')
      expect { JSON.parse(body) }.not_to raise_error
    end
  end

  describe '.run' do
    it 'requires fcgi and serves every request FCGI.each yields' do
      request = build_request
      app = ok_app
      fcgi = Module.new
      fcgi.define_singleton_method(:each) { |&block| block.call(request) }
      stub_const('FCGI', fcgi)
      expect(described_class).to receive(:require).with('fcgi')

      described_class.run(app)

      expect(request.out.string).to start_with("Status: 200\r\n")
      expect(request.finished).to eq(1)
    end
  end

  describe '.app_from' do
    it 'takes the app from the [app, options] pair Rack 2 returns' do
      app = ok_app

      expect(described_class.app_from([app, {}])).to equal(app)
    end

    it 'takes the app as it is on Rack 3' do
      app = ok_app

      expect(described_class.app_from(app)).to equal(app)
    end
  end

  it 'does not load the fcgi gem when v7cms is required' do
    code = 'require "v7cms"; print $LOADED_FEATURES.grep(/\\bfcgi\\b/).empty? && !defined?(FCGI)'
    out, status = Open3.capture2e(RbConfig.ruby, '-Ilib', '-e', code, chdir: V7CMS.gem_root)

    expect(status).to be_success, out
    expect(out).to end_with('true')
  end

  describe 'a body whose close raises' do
    it 'is logged, and nothing else changes' do
      body = Class.new do
        def each
          yield 'x'
        end

        def close
          raise 'close boom'
        end
      end.new
      request = build_request
      out = nil

      expect { out = serve(ok_app({}, body), request) }.not_to raise_error
      expect(out).to eq("Status: 200\r\n\r\nx")
      expect(request.err.string).to include('RuntimeError', 'close boom')
      expect(request.finished).to eq(1)
    end
  end

  describe 'serve on every path' do
    it 'answers 500 and survives when the environment cannot be built' do
      request = build_request
      request.env.define_singleton_method(:delete) { |*| raise 'env boom' }
      called = false
      out = serve(lambda { |_env|
        called = true
        [200, {}, []]
      }, request)

      expect(out).to eq(internal_error)
      expect(called).to be(false)
      expect(request.err.string).to include('env boom')
      expect(request.finished).to eq(1)
    end

    it 'answers 500 when the request cannot give its environment' do
      request = build_request
      request.define_singleton_method(:env) { raise 'no env' }

      expect(serve(ok_app, request)).to eq(internal_error)
      expect(request.finished).to eq(1)
    end

    it 'answers 500 when the rewindable input cannot be created' do
      allow(Rack::RewindableInput).to receive(:new).and_raise('input boom')
      request = build_request

      expect(serve(ok_app, request)).to eq(internal_error)
      expect(request.err.string).to include('input boom')
      expect(request.finished).to eq(1)
    end

    it 'finishes the request, and logs, when closing the input raises' do
      input = Rack::RewindableInput.new(StringIO.new)
      allow(input).to receive(:close).and_raise('close input boom')
      allow(Rack::RewindableInput).to receive(:new).and_return(input)
      request = build_request

      expect { serve(ok_app, request) }.not_to raise_error
      expect(request.err.string).to include('close input boom')
      expect(request.finished).to eq(1)
    end

    it 'logs, and does not raise, when finish raises' do
      request = build_request
      request.define_singleton_method(:finish) { raise 'finish boom' }

      expect { serve(ok_app, request) }.not_to raise_error
      expect(request.err.string).to include('finish boom')
    end
  end

  describe 'a failure while preparing headers' do
    it 'gives a clean 500 when headers is nil' do
      expect(serve(->(_env) { [200, nil, ['body']] })).to eq(internal_error)
    end

    it 'gives a clean 500 when a header value raises on to_s' do
      value = Object.new
      value.define_singleton_method(:to_s) { raise 'to_s boom' }
      request = build_request
      out = serve(ok_app({ 'x-a' => 'fine', 'x-b' => value }), request)

      expect(out).to eq(internal_error)
      expect(request.err.string).to include('to_s boom')
    end

    it 'gives a clean 500 when iterating the headers raises' do
      headers = Object.new
      headers.define_singleton_method(:each) { |*| raise 'each boom' }

      expect(serve(->(_env) { [200, headers, []] })).to eq(internal_error)
    end

    it 'writes the header block with a single print' do
      request = build_request
      prints = []
      allow(request.out).to receive(:print) { |*args| prints << args.join }
      serve(ok_app({ 'x-a' => '1', 'x-b' => '2' }, []), request)

      expect(prints).to eq(["Status: 200\r\nx-a: 1\r\nx-b: 2\r\n\r\n"])
    end
  end

  describe 'header values and keys' do
    it 'splits on CRLF and writes each line under the same key, so no header can be injected' do
      out = serve(ok_app({ 'x-a' => "a\r\nSet-Cookie: x" }))

      expect(out).to include("x-a: a\r\nx-a: Set-Cookie: x\r\n")
      expect(out).not_to include("\r\nSet-Cookie")
    end

    it 'drops a bare carriage return' do
      expect(serve(ok_app({ 'x-a' => "a\rSet-Cookie: x" }))).to include("x-a: aSet-Cookie: x\r\n")
    end

    it 'drops a NUL and other control characters, and DEL' do
      out = serve(ok_app({ 'x-a' => "a\0b\x01c\x1fd\x7fe" }))

      expect(out).to include("x-a: abcde\r\n")
    end

    it 'skips a header whose key is empty or has a control character, a space or a colon' do
      bad = { '' => 'v', "x-a\r\nSet-Cookie" => 'v', 'x a' => 'v', 'x:a' => 'v', "x\0a" => 'v', "x\x7fa" => 'v' }
      out = serve(ok_app(bad.merge('x-ok' => 'fine')))

      expect(out).to eq("Status: 200\r\nx-ok: fine\r\n\r\nhi")
    end

    it 'writes a header only when its name is an HTTP token' do
      good = %w[content-type set-cookie x-content-type-options etag www-authenticate Content-Length X_Under.score
                a!#$%&'*+-.^_`|~9 X]
      bad = ['x/test', 'x[foo]', 'x foo', 'x:foo', "x\tfoo", 'x(a)', 'x,a', 'x;a', 'x=a', 'x@a', 'x"a', 'x\\a', 'x{a}',
             'x<a>', 'x?a', "caf\u00e9", "x-\xFF".b, "x-\u2603", "x-ok\n",]
      headers = (good + bad).to_h { |name| [name, 'v'] }
      out = serve(ok_app(headers)).b

      good.each { |name| expect(out).to include("#{name}: v\r\n".b) }
      bad.each { |name| expect(out).not_to include("#{name.b}: v") }
      expect(out.scan(": v\r\n").length).to eq(good.length)
    end

    it 'still skips rack. names, which are valid tokens' do
      out = serve(ok_app({ 'rack.hijack' => 'x', 'rack.a-b' => 'y', 'racket' => 'z' }))

      expect(out).to eq("Status: 200\r\nracket: z\r\n\r\nhi")
    end

    it 'leaves ordinary values, UTF-8 text and tabs unchanged' do
      out = serve(ok_app({ 'x-a' => "caf\u00e9 \u2603\tend", 'x-b' => 'a, b; c="d"' }))

      expect(out.b).to include("x-a: caf\u00e9 \u2603\tend\r\n".b, 'x-b: a, b; c="d"'.b)
    end

    it 'writes an empty string value as an empty value' do
      expect(serve(ok_app({ 'x-a' => '', 'x-b' => 'y' }))).to eq("Status: 200\r\nx-a: \r\nx-b: y\r\n\r\nhi")
    end

    it 'writes an empty item of an array as an empty value' do
      expect(serve(ok_app({ 'x-a' => ['a', ''] }))).to include("x-a: a\r\nx-a: \r\n\r\n")
    end

    it 'does not add an empty line for a value that only ends with a newline' do
      out = serve(ok_app({ 'x-a' => "a\n" }))

      expect(out).to eq("Status: 200\r\nx-a: a\r\n\r\nhi")
    end

    it 'writes one empty line for a value that is only a newline' do
      expect(serve(ok_app({ 'x-a' => "\n" }))).to eq("Status: 200\r\nx-a: \r\n\r\nhi")
    end

    it 'writes a value of only removed control characters as an empty value' do
      expect(serve(ok_app({ 'x-a' => "\0\x01" }))).to include("x-a: \r\n")
    end

    it 'does not crash on a value with invalid UTF-8 bytes' do
      out = serve(ok_app({ 'x-a' => "a\xFFb" }))

      expect(out.b).to include("x-a: a\xFFb\r\n".b)
    end
  end

  describe 'which Rack it is running on' do
    after { described_class.remove_instance_variable(:@rack2) if described_class.instance_variable_defined?(:@rack2) }

    def rack2_with(release)
      described_class.remove_instance_variable(:@rack2) if described_class.instance_variable_defined?(:@rack2)
      allow(Rack).to receive(:release).and_return(release)
      described_class.send(:rack2?)
    end

    it 'decides by the major version, so a Rack 3 prerelease is Rack 3' do
      expect(rack2_with('3.0.0.beta1')).to be(false)
      expect(rack2_with('2.2.26')).to be(true)
      expect(rack2_with('3.2.9')).to be(false)
    end

    it 'decides once per process' do
      expect(rack2_with('2.2.26')).to be(true)
      allow(Rack).to receive(:release).and_return('3.2.9')

      expect(described_class.send(:rack2?)).to be(true)
      expect(Rack).not_to receive(:release)
      described_class.send(:rack2?)
    end
  end

  describe 'errors that are not survived' do
    it 'logs and re-raises NoMemoryError, still finishing the request' do
      request = build_request

      expect { serve(->(_env) { raise NoMemoryError, 'out of memory' }, request) }.to raise_error(NoMemoryError)
      expect(request.err.string).to include('NoMemoryError', 'out of memory')
      expect(request.finished).to eq(1)
    end

    it 'still catches other errors, such as a NotImplementedError' do
      expect(serve(->(_env) { raise NotImplementedError })).to eq(internal_error)
    end
  end

  describe V7CMS::FastCGI::Input do
    let(:input) { described_class.new(StringIO.new(+'hello world')) }

    it 'returns nil and empties the buffer at the end of input' do
      input.read
      buffer = +'stale'

      expect(input.read(4, buffer)).to be_nil
      expect(buffer).to eq('')
    end

    it 'returns the data and fills the buffer otherwise' do
      buffer = +'stale'

      expect(input.read(5, buffer)).to eq('hello')
      expect(buffer).to eq('hello')
    end

    it 'passes binary data with invalid UTF-8 bytes through byte for byte' do
      bytes = (0..255).map(&:chr).join.b * 3
      binary = described_class.new(StringIO.new(bytes.dup))
      buffer = +''
      got = +''.b
      while (chunk = binary.read(100, buffer))
        got << chunk.b
        expect(buffer.b).to eq(chunk.b)
      end

      expect(got).to eq(bytes)
    end
  end

  describe 'larger bodies' do
    def digest_app
      lambda { |env|
        input = env['rack.input']
        digest = Digest::SHA256.new
        while (chunk = input.read(65_536))
          digest.update(chunk)
        end
        [200, {}, [digest.hexdigest]]
      }
    end

    it 'reads a 3 MB body through serve intact' do
      data = Random.new(42).bytes(3 * 1024 * 1024)
      request = build_request(env: { 'REQUEST_METHOD' => 'POST', 'CONTENT_LENGTH' => data.bytesize.to_s }, body: data)
      out = serve(digest_app, request)

      expect(out.split("\r\n\r\n", 2).last).to eq(Digest::SHA256.hexdigest(data))
    end

    it 'parses a multipart form upload with the application\'s own request parsing' do
      boundary = 'v7cmsBoundary7f3a'
      file = Random.new(7).bytes(2 * 1024 * 1024)
      head = "--#{boundary}\r\nContent-Disposition: form-data; name=\"title\"\r\n\r\nA title\r\n" \
             "--#{boundary}\r\nContent-Disposition: form-data; name=\"file\"; filename=\"blob.bin\"\r\n" \
             "Content-Type: application/octet-stream\r\n\r\n"
      body = head.b + file + "\r\n--#{boundary}--\r\n".b
      app = lambda { |env|
        params = Rack::Request.new(env).POST
        upload = params['file']
        data = upload[:tempfile].read
        info = { title: params['title'], name: upload[:filename], size: data.bytesize,
                 sha256: Digest::SHA256.hexdigest(data) }
        [200, {}, [JSON.generate(info)]]
      }
      request = build_request(env: { 'REQUEST_METHOD' => 'POST', 'CONTENT_TYPE' => "multipart/form-data; boundary=#{boundary}",
                                     'CONTENT_LENGTH' => body.bytesize.to_s }, body: body)

      result = JSON.parse(serve(app, request).split("\r\n\r\n", 2).last)

      expect(result).to eq('title' => 'A title', 'name' => 'blob.bin', 'size' => file.bytesize,
                           'sha256' => Digest::SHA256.hexdigest(file))
    end
  end

  describe 'responses without a body' do
    it 'writes only the header block for a HEAD response with an empty body' do
      request = build_request(env: { 'REQUEST_METHOD' => 'HEAD' })

      expect(serve(ok_app({ 'content-length' => '12' }, []), request)).to eq("Status: 200\r\ncontent-length: 12\r\n\r\n")
    end

    it 'writes only the header block for a 204' do
      expect(serve(->(_env) { [204, { 'x-a' => 'b' }, []] })).to eq("Status: 204\r\nx-a: b\r\n\r\n")
    end

    it 'writes no body bytes for a HEAD request to the real application' do
      request = build_request(env: { 'REQUEST_METHOD' => 'HEAD', 'PATH_INFO' => '/health', 'REQUEST_PATH' => '/health' })
      _head, body = serve(app, request).split("\r\n\r\n", 2)

      expect(body.to_s).to eq('')
    end
  end
end

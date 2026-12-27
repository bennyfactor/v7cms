# frozen_string_literal: true

require 'spec_helper'
require 'stringio'
require 'json'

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
          stream.close
          stream.write(stream.closed? ? 'closed' : 'open')
        end
      end.new

      expect(serve(ok_app({}, body))).to end_with("\r\n\r\none two closed")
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
    expect(described_class.method(:run).owner).to eq(described_class.singleton_class)
    expect($LOADED_FEATURES.grep(%r{/fcgi\.(rb|so|bundle)\z})).to be_empty
  end
end

# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'The answer to an API request without a login', type: :request do
  let(:root) { Dir.mktmpdir('v7cms-unauthorized') }
  let(:htaccess_path) { File.join(root, '.htaccess') }
  let(:handback) { '/__v7cms_unauthorized__' }
  let(:apache) { { 'SERVER_SOFTWARE' => 'Apache' } }
  let(:browser) { { 'HTTP_ACCEPT' => 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8' } }

  before do
    allow(V7CMS).to receive(:project_root).and_return(root)
    env 'rack.session', {}
  end

  after { FileUtils.remove_entry(root) }

  def app
    CMS
  end

  def visit(path, env = {}, verb: :get)
    send(verb, path, {}, env)
    last_response
  end

  def expect_json_unauthorized(response)
    expect(response.status).to eq(401)
    expect(response.headers['Content-Type'].to_s).to start_with('application/json')
    expect(JSON.parse(response.body)).to eq('error' => 'Unauthorized')
  end

  # Header names the app itself sets: the response without what the session,
  # cookie and rack-protection middleware add to every response.
  def own_header_names(response)
    response.headers.keys.map(&:downcase) - %w[set-cookie x-xss-protection x-content-type-options x-frame-options]
  end

  def header(response, name)
    response.headers.find { |key, _| key.casecmp?(name) }&.last
  end

  def expect_not_stored(response)
    expect(header(response, 'Cache-Control')).to eq('no-store')
  end

  def wire_site_401_page
    FileUtils.mkdir_p(File.join(root, 'error'))
    File.write(File.join(root, 'error', '401.shtml'), '<!--#include virtual="/head.html" -->sign in')
    HtaccessGenerator.generate
  end

  describe 'the Accept header' do
    it 'gives JSON when Accept is missing' do
      expect_json_unauthorized(visit('/api/posts'))
    end

    it 'gives JSON for */*, as curl and fetch send' do
      expect_json_unauthorized(visit('/api/posts', { 'HTTP_ACCEPT' => '*/*' }))
    end

    it 'gives JSON for application/json' do
      expect_json_unauthorized(visit('/api/posts', { 'HTTP_ACCEPT' => 'application/json' }))
    end

    it 'gives JSON when both text/html and application/json are listed' do
      expect_json_unauthorized(visit('/api/posts', { 'HTTP_ACCEPT' => 'text/html, application/json' }))
      expect_json_unauthorized(visit('/api/posts', { 'HTTP_ACCEPT' => 'application/json;q=0.9, text/html' }))
    end

    it 'gives JSON for text/plain only' do
      expect_json_unauthorized(visit('/api/posts', { 'HTTP_ACCEPT' => 'text/plain' }))
    end

    def html?(accept)
      response = visit('/api/posts', { 'HTTP_ACCEPT' => accept })
      expect(response.status).to eq(401)
      response.content_type.to_s.include?('text/html')
    end

    describe 'q-values' do
      it 'ignores text/html;q=0, which is not acceptable' do
        expect(html?('text/html;q=0')).to be(false)
        expect(html?('text/html;q=0, text/plain')).to be(false)
      end

      it 'ignores application/json;q=0 when text/html is listed' do
        expect(html?('text/html, application/json;q=0')).to be(true)
      end

      it 'takes q=0.0 and q=0.000 as zero' do
        expect(html?('text/html;q=0.0')).to be(false)
        expect(html?('text/html;q=0.000')).to be(false)
        expect(html?('text/html, application/json;q=0.0')).to be(true)
      end

      it 'does not take a small q as zero' do
        expect(html?('text/html;q=0.1')).to be(true)
        expect(html?('text/html;q=0.001')).to be(true)
        expect(html?('text/html;q=1')).to be(true)
        expect(html?('text/html;q=1.0')).to be(true)
      end

      it 'still gives JSON when both are acceptable, whatever their q-values' do
        expect(html?('text/html;q=0.9, application/json;q=0.1')).to be(false)
        expect(html?('text/html;q=0.1, application/json;q=1')).to be(false)
      end

      it 'is case-insensitive about the type and the parameter name' do
        expect(html?('TEXT/HTML')).to be(true)
        expect(html?('Text/Html, Application/JSON')).to be(false)
        expect(html?('TEXT/HTML;Q=0')).to be(false)
        expect(html?('text/html, APPLICATION/JSON;Q=0')).to be(true)
      end

      it 'tolerates spaces around the semicolon and the equals sign' do
        expect(html?('text/html ; q = 0')).to be(false)
        expect(html?('text/html;  q=0.0 ')).to be(false)
        expect(html?(' text/html ,  application/json ; q = 0 ')).to be(true)
        expect(html?('text/html ; q = 0.8')).to be(true)
      end

      it 'takes a malformed q as a malformed header, which gets JSON' do
        ['text/html;q=abc', 'text/html;q=', 'text/html;q=1.5', 'text/html;q=-1', 'text/html;q=0.1234',
         'text/html;q=0,5', 'text/html;q=0x1', 'text/html;q=1e0', 'text/html;q=.5',].each do |accept|
          expect(html?(accept)).to be(false), accept
        end
      end

      it 'takes other parameters as they are' do
        expect(html?('text/html;level=1')).to be(true)
        expect(html?('text/html;charset=utf-8;q=0')).to be(false)
        expect(html?('text/html;level=1;q=0.5')).to be(true)
      end
    end

    describe 'odd headers' do
      it 'gives JSON for an empty header' do
        expect_json_unauthorized(visit('/api/posts', { 'HTTP_ACCEPT' => '' }))
      end

      it 'gives JSON for punctuation, empty entries and a lone semicolon' do
        [',', ',,,', ';', ';;q=0', 'text/html;', ' , ', '=', ';=;', 'q=0'].each do |accept|
          response = visit('/api/posts', { 'HTTP_ACCEPT' => accept })
          expect(response.status).to eq(401), accept
        end
        expect(html?(',,, text/html,,')).to be(true)
        expect(html?('text/html;')).to be(true)
        expect(html?(';')).to be(false)
      end

      it 'copes with a 10 KB header of junk' do
        expect_json_unauthorized(visit('/api/posts', { 'HTTP_ACCEPT' => 'x/y;q=zz, ' * 1200 }))
        expect_json_unauthorized(visit('/api/posts', { 'HTTP_ACCEPT' => ';' * 10_240 }))
        expect_json_unauthorized(visit('/api/posts', { 'HTTP_ACCEPT' => 'a' * 10_240 }))
      end

      it 'still sees text/html in a 10 KB header' do
        expect(html?("#{'text/plain, ' * 800}text/html")).to be(true)
        expect(html?("#{'text/plain, ' * 800}text/html, application/json")).to be(false)
      end
    end

    describe 'quoted parameters' do
      it 'does not split on a comma inside a quoted value' do
        expect(html?('text/html, application/json;profile="a,b";q=0')).to be(true)
      end

      it 'does not read a q-value inside a quoted value' do
        expect(html?('text/html;profile="a;q=0"')).to be(true)
      end

      it 'honours a backslash-escaped quote inside a quoted value' do
        expect(html?('text/html;profile="a\"b,c", application/json;q=0')).to be(true)
        expect(html?('text/html;profile="a\\\\", application/json;q=0')).to be(true)
        expect(html?('text/html;profile="x\"y;q=0"')).to be(true)
      end

      it 'still reads a q-value after a quoted value' do
        expect(html?('text/html;profile="a,b";q=0')).to be(false)
      end

      it 'gives JSON when a quote is never closed' do
        expect_json_unauthorized(visit('/api/posts', { 'HTTP_ACCEPT' => 'text/html;profile="abc' }))
        expect_json_unauthorized(visit('/api/posts', { 'HTTP_ACCEPT' => 'text/html, application/json;a="b,c' }))
        expect_json_unauthorized(visit('/api/posts', { 'HTTP_ACCEPT' => 'text/html;a="b\"' }))
      end

      it 'copes with hostile input in linear time' do
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        ['"' * 10_240, '\\"' * 5_000, ',' * 10_240, 'text/html;a="' * 800, "text/html;a=\"#{'\\' * 10_000}"].each do |accept|
          response = visit('/api/posts', { 'HTTP_ACCEPT' => accept })
          expect(response.status).to eq(401)
        end
        expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 2
      end
    end

    it 'gives HTML to a browser address-bar request' do
      response = visit('/api/posts', browser)
      expect(response.status).to eq(401)
      expect(response.content_type).to include('text/html')
    end

    it 'gives HTML to a browser request for a path no route matches' do
      response = visit('/api/no-such-route', browser)
      expect(response.status).to eq(401)
      expect(response.content_type).to include('text/html')
    end

    it 'gives HTML to a HEAD request from a browser' do
      response = visit('/api/posts', browser, verb: :head)
      expect(response.status).to eq(401)
      expect(response.content_type).to include('text/html')
    end

    it 'always gives JSON to a POST, PUT or DELETE' do
      [:post, :put, :delete].each do |verb|
        expect_json_unauthorized(visit('/api/posts', browser, verb: verb))
      end
    end

    it 'gives JSON from a route that calls require_login itself' do
      allow(V7CMS::Application).to receive(:public_api_route?).and_return(true)
      expect_json_unauthorized(visit('/api/users', { 'HTTP_ACCEPT' => 'application/json' }))
    end

    it 'gives HTML from a route that calls require_login itself, to a browser' do
      allow(V7CMS::Application).to receive(:public_api_route?).and_return(true)
      response = visit('/api/users', browser)
      expect(response.status).to eq(401)
      expect(response.content_type).to include('text/html')
    end
  end

  describe 'the built-in page' do
    subject(:response) { visit('/api/posts', browser) }

    it 'is a small HTML page that says sign in is required and links to the admin sign-in' do
      expect(response.body).to include('Sign in required')
      expect(response.body).to include('href="/admin/"')
    end

    it 'has no script, no stylesheet link and no layout' do
      expect(response.body).not_to include('<script')
      expect(response.body).not_to include('<link')
      expect(response.body).not_to include('<nav')
    end

    it 'sends exactly these headers of its own: no WWW-Authenticate, no Location' do
      expect(own_header_names(response)).to contain_exactly('content-type', 'content-length', 'cache-control', 'vary')
      expect(header(response, 'Content-Type')).to eq('text/html;charset=utf-8')
      expect(header(response, 'Vary')).to eq('Accept')
    end

    it 'must not be stored by a cache' do
      expect_not_stored(response)
    end

    it 'needs no database' do
      allow(V7CMS::Setting).to receive(:instance).and_raise('no database')
      expect(visit('/api/posts', browser).status).to eq(401)
    end
  end

  describe 'the JSON answer' do
    it 'sends exactly these headers of its own for a GET: JSON, no-store, Vary' do
      response = visit('/api/posts', { 'HTTP_ACCEPT' => 'application/json' })
      expect(own_header_names(response)).to contain_exactly('content-type', 'content-length', 'cache-control', 'vary')
      expect(header(response, 'Content-Type')).to eq('application/json')
      expect(header(response, 'Vary')).to eq('Accept')
      expect_not_stored(response)
    end

    it 'sends the same for a HEAD request that does not prefer HTML' do
      response = visit('/api/posts', {}, verb: :head)
      expect(response.status).to eq(401)
      expect(header(response, 'Vary')).to eq('Accept')
      expect_not_stored(response)
    end

    it 'sends no Vary for a POST, PUT or DELETE, but still no-store and JSON' do
      [:post, :put, :delete].each do |verb|
        response = visit('/api/posts', browser, verb: verb)
        expect(own_header_names(response)).to contain_exactly('content-type', 'content-length', 'cache-control')
        expect(header(response, 'Content-Type')).to eq('application/json')
        expect_not_stored(response)
      end
    end

    it 'sends the same from a route that calls require_login itself' do
      allow(V7CMS::Application).to receive(:public_api_route?).and_return(true)
      response = visit('/api/users', { 'HTTP_ACCEPT' => 'application/json' })
      expect(header(response, 'Content-Type')).to eq('application/json')
      expect_not_stored(response)
      expect(header(response, 'Vary')).to eq('Accept')
    end

    it 'is also JSON on the two non-/api/ paths require_login guards' do
      %w[/api-docs.html /api-spec.json].each do |path|
        response = visit(path, { 'HTTP_ACCEPT' => 'application/json' })
        expect_json_unauthorized(response)
        expect_not_stored(response)
      end
    end
  end

  describe 'under Apache with the site 401 page wired' do
    before { wire_site_401_page }

    it 'names the 401 page in the generated .htaccess' do
      expect(File.read(htaccess_path)).to match(%r{^ErrorDocument 401 /error/401\.})
    end

    it 'hands a browser request back: 200, Location, empty body, HTML' do
      response = visit('/api/posts', apache.merge(browser))
      expect(response.status).to eq(200)
      expect(response.headers['Location']).to eq(handback)
      expect(response.body).to eq('')
      expect(response.content_type).to include('text/html')
    end

    it 'sends exactly these headers of its own: no WWW-Authenticate, Location only to the hand-back path' do
      response = visit('/api/posts', apache.merge(browser))
      expect(own_header_names(response)).to contain_exactly('content-type', 'content-length', 'cache-control', 'vary', 'location')
      expect(header(response, 'Location')).to eq(handback)
      expect(header(response, 'Content-Length').to_s).to eq('0')
      expect_not_stored(response)
    end

    it 'hands back an unknown /api/ path too' do
      expect(visit('/api/nothing', apache.merge(browser)).headers['Location']).to eq(handback)
    end

    it 'still gives JSON to a request that does not prefer HTML' do
      expect_json_unauthorized(visit('/api/posts', apache.merge('HTTP_ACCEPT' => '*/*')))
      expect_json_unauthorized(visit('/api/posts', apache))
    end

    it 'gives JSON to a POST' do
      expect_json_unauthorized(visit('/api/posts', apache.merge(browser), verb: :post))
    end

    it 'answers with the built-in page for a static build' do
      response = visit('/api/posts', apache.merge(browser).merge('v7cms.static_build' => true))
      expect(response.status).to eq(401)
      expect(response.body).to include('Sign in required')
    end

    it 'notices a rewritten .htaccess' do
      expect(visit('/api/posts', apache.merge(browser)).status).to eq(200)

      File.write(htaccess_path, "ErrorDocument 404 /public/404.built\n")
      File.utime(Time.now + 60, Time.now + 60, htaccess_path)
      expect(visit('/api/posts', apache.merge(browser)).status).to eq(401)
    end

    it 'does not take a 404 page for the 401 page' do
      File.write(htaccess_path, "ErrorDocument 404 /error/404.html\n")
      expect(visit('/api/posts', apache.merge(browser)).status).to eq(401)
    end

    it 'answers the built-in page when the .htaccess has the 401 error document but not the rewrite rule (0.4.8 to 0.4.11)' do
      stale = File.readlines(htaccess_path).grep_v(/__v7cms_unauthorized__/).join
      expect(stale).to include('ErrorDocument 401 /error/401.shtml')
      File.write(htaccess_path, stale)
      File.utime(Time.now + 60, Time.now + 60, htaccess_path)

      response = visit('/api/posts', apache.merge(browser))
      expect(response.status).to eq(401)
      expect(response.headers['Location']).to be_nil
      expect(response.body).to include('Sign in required')
    end

    it 'answers the built-in page when only the rewrite rule is there' do
      File.write(htaccess_path, "RewriteRule ^__v7cms_unauthorized__/?$ - [R=401,L]\nErrorDocument 404 /error/404.html\n")
      response = visit('/api/posts', apache.merge(browser))
      expect(response.status).to eq(401)
      expect(response.body).to include('Sign in required')
    end

    it 'hands back again once both lines are there' do
      File.write(htaccess_path, "ErrorDocument 401 /error/401.shtml\n")
      File.utime(Time.now + 60, Time.now + 60, htaccess_path)
      expect(visit('/api/posts', apache.merge(browser)).status).to eq(401)

      File.write(htaccess_path, "RewriteRule ^__v7cms_unauthorized__/?$ - [R=401,L]\nErrorDocument 401 /error/401.shtml\n")
      File.utime(Time.now + 120, Time.now + 120, htaccess_path)
      expect(visit('/api/posts', apache.merge(browser)).status).to eq(200)
    end
  end

  describe 'without the site 401 page wired' do
    it 'answers the built-in page under Apache' do
      HtaccessGenerator.generate
      expect(File.read(htaccess_path)).not_to match(%r{^ErrorDocument 401 /error/401\.})
      response = visit('/api/posts', apache.merge(browser))
      expect(response.status).to eq(401)
      expect(response.headers['Location']).to be_nil
      expect(response.body).to include('Sign in required')
    end

    it 'answers the built-in page when there is no .htaccess' do
      response = visit('/api/posts', apache.merge(browser))
      expect(response.status).to eq(401)
      expect(response.body).to include('Sign in required')
    end

    it 'answers the built-in page when not under Apache' do
      wire_site_401_page
      response = visit('/api/posts', { 'SERVER_SOFTWARE' => 'puma 6.4.0' }.merge(browser))
      expect(response.status).to eq(401)
      expect(response.body).to include('Sign in required')
    end
  end

  describe 'the generated .htaccess' do
    it 'has the 401 rule, before the rule that sends requests to the app' do
      HtaccessGenerator.generate
      lines = File.read(htaccess_path).lines.map(&:strip)
      rule = lines.index('RewriteRule ^__v7cms_unauthorized__/?$ - [R=401,L]')

      expect(rule).not_to be_nil
      expect(lines.index('RewriteRule ^__v7cms_not_found__/?$ - [R=404,L]')).to be < rule
      expect(lines.index('RewriteRule ^(.*)$ /index.fcgi/$1 [QSA,E=is_fcgi_request:1,L]')).to be > rule
    end
  end

  describe 'the request log' do
    around do |example|
      saved = ENV.fetch('V7CMS_REQUEST_LOG', nil)
      ENV['V7CMS_REQUEST_LOG'] = '1'
      V7CMS::RequestLog.reset!
      example.run
    ensure
      saved.nil? ? ENV.delete('V7CMS_REQUEST_LOG') : ENV['V7CMS_REQUEST_LOG'] = saved
      V7CMS::RequestLog.reset!
    end

    def entries
      log_file = File.join(root, 'log', "requests-#{Time.now.strftime('%Y-%m-%d')}.log")
      File.readlines(log_file, chomp: true).map { |line| line.split("\t")[1..] }
    end

    it 'records a handed-back 401 as status 401 with the hand-back marker' do
      wire_site_401_page
      visit('/api/posts', apache.merge(browser))

      expect(entries).to eq([%w[GET /api/posts 401 handed-back]])
    end

    it 'records the built-in page as a plain 401' do
      visit('/api/posts', browser)

      expect(entries).to eq([%w[GET /api/posts 401]])
    end
  end
end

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
    expect(JSON.parse(response.body)).to eq('error' => 'Unauthorized')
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

    it 'sends no WWW-Authenticate header' do
      expect(response.headers).not_to have_key('WWW-Authenticate')
      expect(response.headers).not_to have_key('www-authenticate')
    end

    it 'needs no database' do
      allow(V7CMS::Setting).to receive(:instance).and_raise('no database')
      expect(visit('/api/posts', browser).status).to eq(401)
    end

    it 'does not touch Location' do
      expect(response.headers['Location']).to be_nil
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
      expect(response.headers).not_to have_key('WWW-Authenticate')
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
    it 'is told about the hand-back by the same Location header (see request_log_spec)' do
      wire_site_401_page
      response = visit('/api/posts', apache.merge(browser))
      expect(response.headers['Location']).to eq(V7CMS::Application::UNAUTHORIZED_HANDBACK_PATH)
    end
  end
end

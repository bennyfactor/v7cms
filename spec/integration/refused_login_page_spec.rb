# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'The answer to a login the admin list refuses', type: :request do
  let(:root) { Dir.mktmpdir('v7cms-refused-login') }
  let(:htaccess_path) { File.join(root, '.htaccess') }
  let(:handback) { '/__v7cms_forbidden__' }
  let(:apache) { { 'SERVER_SOFTWARE' => 'Apache' } }
  # The callback is a navigation from the provider's site, which is what made
  # rack-protection replace the old JSON answer with a bare "Forbidden".
  let(:from_google) { { 'HTTP_REFERER' => 'https://accounts.google.com/' } }

  before do
    allow(V7CMS).to receive(:project_root).and_return(root)
    OmniAuth.config.test_mode = true
    OmniAuth.config.mock_auth[:google_oauth2] = OmniAuth::AuthHash.new(
      'provider' => 'google_oauth2', 'uid' => '12345', 'info' => { 'email' => 'someone@example.com' }
    )
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('ADMIN_EMAILS').and_return('admin@example.com')
  end

  after { FileUtils.remove_entry(root) }

  # The protection middleware the app leaves out in the test environment: it
  # is what replaced the old JSON answers with a bare "Forbidden".
  def app
    Rack::Builder.new do
      use Rack::Protection, **V7CMS::Application::PROTECTION_OPTIONS
      run CMS
    end
  end

  def expect_built_in_refusal(response)
    expect(response.status).to eq(403)
    expect(response.headers['Location']).to be_nil
    expect(response.content_type).to include('text/html')
    expect(response.body).to include('not an administrator')
    expect(response.body).to include('href="/admin/"')
    expect(response.body).not_to include('#include')
  end

  def callback(env = {})
    get '/auth/google_oauth2/callback', {}, from_google.merge(env)
    last_response
  end

  def wire_site_403_page
    FileUtils.mkdir_p(File.join(root, 'error'))
    page = File.join(root, 'error', '403.shtml')
    File.write(page, '<!--#include virtual="/head.html" -->keep out')
    # The memoized file resolver still points at the real project.
    allow(CMS).to receive(:find_error_page).and_call_original
    allow(CMS).to receive(:find_error_page).with(403).and_return(page)
    HtaccessGenerator.generate
  end

  describe 'without a site 403 page' do
    it 'answers 403 with an HTML page that says the account is not an admin here' do
      response = callback
      expect(response.status).to eq(403)
      expect(response.content_type).to include('text/html')
      expect(response.body).to include('not an administrator')
      expect(response.body).to include('href="/admin/"')
    end

    it 'does not name the address that was refused' do
      expect(callback.body).not_to include('someone@example.com')
    end

    it 'creates no user and no login' do
      expect { callback }.not_to change(User, :count)
      get '/api/auth/me'
      expect(JSON.parse(last_response.body)).to eq('logged_in' => false)
    end

    it 'answers the same way when ADMIN_EMAILS is not set' do
      allow(ENV).to receive(:[]).with('ADMIN_EMAILS').and_return(nil)
      response = callback
      expect(response.status).to eq(403)
      expect(response.content_type).to include('text/html')
    end

    it 'is not stored by a cache' do
      expect(callback.headers.find { |key, _| key.casecmp?('cache-control') }&.last).to eq('no-store')
    end
  end

  describe 'under Apache with the site 403 page wired' do
    before { wire_site_403_page }

    it 'reserves the hand-back path in the generated .htaccess' do
      expect(File.read(htaccess_path)).to match(%r{^RewriteRule \^__v7cms_forbidden__/\?\$ - \[R=403,L\]$})
    end

    it 'hands the request back: 200, Location, empty body, HTML' do
      response = callback(apache)
      expect(response.status).to eq(200)
      expect(response.headers['Location']).to eq(handback)
      expect(response.body).to eq('')
      expect(response.content_type).to include('text/html')
    end

    it 'answers the built-in page when the .htaccess has the error document but not the rule' do
      stale = File.readlines(htaccess_path).grep_v(/__v7cms_forbidden__/).join
      File.write(htaccess_path, stale)
      File.utime(Time.now + 60, Time.now + 60, htaccess_path)

      expect_built_in_refusal(callback(apache))
    end

    it 'does not hand back outside Apache' do
      expect_built_in_refusal(callback('SERVER_SOFTWARE' => 'puma 6.4.0'))
    end
  end

  describe 'a sign-in that did not complete' do
    def failure(env = {})
      get '/auth/failure', { message: 'csrf_detected', strategy: 'google_oauth2' }, from_google.merge(env)
      last_response
    end

    it 'answers 401 with an HTML page even though the request comes from the provider' do
      response = failure
      expect(response.status).to eq(401)
      expect(response.content_type).to include('text/html')
      expect(response.body).to include('href="/admin/"')
    end

    it 'is handed back to the site 401 page under Apache when that page is wired' do
      FileUtils.mkdir_p(File.join(root, 'error'))
      File.write(File.join(root, 'error', '401.shtml'), 'sign in')
      HtaccessGenerator.generate

      response = failure(apache)
      expect(response.status).to eq(200)
      expect(response.headers['Location']).to eq('/__v7cms_unauthorized__')
      expect(response.body).to eq('')
    end
  end

  it 'keeps the hand-back path out of reach of a redirect' do
    expect(V7CMS::Redirect::FORBIDDEN_HANDBACK_PATH).to eq(V7CMS::Application::FORBIDDEN_HANDBACK_PATH)
    redirect = V7CMS::Redirect.new(short_path: handback, target_path: '/pages/about')
    expect(redirect).not_to be_valid
  end
end

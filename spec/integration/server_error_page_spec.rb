# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

# A request the app fails on is answered 500. Under Apache with the site's own
# 500 page wired, the request is handed back so Apache serves that page.
RSpec.describe "The site's own 500 page", type: :request do
  let(:root) { Dir.mktmpdir('v7cms-server-error') }
  let(:htaccess_path) { File.join(root, '.htaccess') }
  let(:handback) { '/__v7cms_server_error__' }
  let(:apache) { { 'SERVER_SOFTWARE' => 'Apache' } }

  before do
    allow(V7CMS).to receive(:project_root).and_return(root)
    allow(V7CMS::FeedGenerator).to receive(:new).and_raise(StandardError, 'secret detail')
  end

  after { FileUtils.remove_entry(root) }

  def app
    CMS
  end

  def failing(path, env = {}, verb: :get)
    send(verb, path, {}, env)
    last_response
  end

  def wire_site_page(name = '500.shtml')
    FileUtils.mkdir_p(File.join(root, 'error'))
    page = File.join(root, 'error', name)
    File.write(page, '<!--#include virtual="/head.html" -->broken')
    HtaccessGenerator.generate
    # The memoized file resolver still points at the real project.
    allow(CMS).to receive(:find_error_page).and_call_original
    allow(CMS).to receive(:find_error_page).with(500).and_return(page)
  end

  def expect_plain_error(response)
    expect(response.status).to eq(500)
    expect(response.headers['Location']).to be_nil
    expect(response.body).to eq('Internal Server Error')
  end

  it 'fails the way these examples assume' do
    expect(failing('/feed/rss').status).to eq(500)
  end

  describe 'the generated .htaccess' do
    it 'reserves the hand-back path' do
      wire_site_page
      expect(File.read(htaccess_path)).to match(%r{^RewriteRule \^__v7cms_server_error__/\?\$ - \[R=500,L\]$})
      expect(File.read(htaccess_path)).to match(%r{^ErrorDocument 500 /error/500\.shtml$})
    end
  end

  describe 'under Apache with the page wired' do
    before { wire_site_page }

    it 'hands the request back: 200, Location, empty body, HTML, not stored' do
      response = failing('/feed/rss', apache)
      expect(response.status).to eq(200)
      expect(response.headers['Location']).to eq(handback)
      expect(response.body).to eq('')
      expect(response.content_type).to include('text/html')
      expect(response.headers.find { |key, _| key.casecmp?('cache-control') }&.last).to eq('no-store')
    end

    it 'does not hand an API request back' do
      allow(V7CMS::Setting).to receive(:instance).and_raise(StandardError, 'secret detail')
      response = failing('/api/settings', apache.merge('rack.session' => { user_id: admin_id }))
      expect(response.status).to eq(500)
      expect(response.headers['Location']).to be_nil
    end

    it 'does not hand back outside Apache, and never sends the page file unprocessed' do
      expect_plain_error(failing('/feed/rss', { 'SERVER_SOFTWARE' => 'puma 6.4.0' }))
    end

    it 'does not hand back during a static build' do
      V7CMS::Setting.instance.update!(site_url: 'https://example.com')
      expect_plain_error(failing('/feed/rss', apache.merge('v7cms.static_build' => true)))
    end

    it 'does not hand back when the .htaccess has the error document but not the rule' do
      stale = File.readlines(htaccess_path).grep_v(/__v7cms_server_error__/).join
      File.write(htaccess_path, stale)
      File.utime(Time.now + 60, Time.now + 60, htaccess_path)

      expect_plain_error(failing('/feed/rss', apache))
    end

    it 'never repeats the error message' do
      expect(failing('/feed/rss', apache).body).not_to include('secret detail')
      expect(failing('/feed/rss').body).not_to include('secret detail')
    end
  end

  it 'still sends a plain .html page of the site as it is when it cannot hand back' do
    wire_site_page('500.html')
    response = failing('/feed/rss', { 'SERVER_SOFTWARE' => 'puma 6.4.0' })
    expect(response.status).to eq(500)
    expect(response.body).to include('broken')
  end

  it 'answers the plain text without a page' do
    HtaccessGenerator.generate
    expect_plain_error(failing('/feed/rss', apache))
  end

  it 'keeps the hand-back path out of reach of a redirect' do
    expect(V7CMS::Redirect::SERVER_ERROR_HANDBACK_PATH).to eq(V7CMS::Application::SERVER_ERROR_HANDBACK_PATH)
    expect(V7CMS::Redirect.new(short_path: handback, target_path: '/pages/about')).not_to be_valid
  end

  def admin_id
    V7CMS::User.create!(email: 'admin@example.com', provider: 'google', uid: '1', name: 'A', admin: true).id
  end
end

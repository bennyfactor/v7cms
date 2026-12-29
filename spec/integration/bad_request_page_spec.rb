# frozen_string_literal: true

require 'spec_helper'
require 'rack/mock'
require 'tmpdir'

# A path that is not valid UTF-8 is answered 400 (see
# invalid_path_bytes_spec.rb). A browser gets the site's own 400 page for it
# when Apache can serve one.
BAD_PATH = "/pages/\xC0\xAF"

RSpec.describe "The site's own 400 page", type: :request do
  let(:root) { Dir.mktmpdir('v7cms-bad-request') }
  let(:htaccess_path) { File.join(root, '.htaccess') }
  let(:handback) { '/__v7cms_bad_request__' }
  let(:apache) { { 'SERVER_SOFTWARE' => 'Apache' } }
  let(:browser) { { 'HTTP_ACCEPT' => 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8' } }

  before { allow(V7CMS).to receive(:project_root).and_return(root) }

  after { FileUtils.remove_entry(root) }

  def call(path, extra = {}, method: 'GET')
    env = Rack::MockRequest.env_for('/', method: method).merge(extra)
    env['PATH_INFO'] = path.b
    status, headers, body = CMS.call(env)
    text = +''
    body.each { |part| text << part.to_s }
    body.close if body.respond_to?(:close)
    [status, headers.transform_keys(&:downcase), text]
  end

  def wire_site_400_page
    FileUtils.mkdir_p(File.join(root, 'error'))
    File.write(File.join(root, 'error', '400.shtml'), '<!--#include virtual="/head.html" -->what')
    HtaccessGenerator.generate
  end

  def expect_plain_bad_request(answer)
    status, headers, text = answer
    expect(status).to eq(400)
    expect(headers['content-type']).to start_with('text/plain')
    expect(headers['location']).to be_nil
    expect(text).to eq("Bad Request\n")
  end

  describe 'the generated .htaccess' do
    it 'names the page, reserves the hand-back path and lets Apache fetch the page' do
      wire_site_400_page
      text = File.read(htaccess_path)

      expect(text).to match(%r{^ErrorDocument 400 /error/400\.shtml$})
      expect(text).to match(%r{^RewriteRule \^__v7cms_bad_request__/\?\$ - \[R=400,L\]$})
      guard = text.lines.find { |line| line.start_with?('RewriteRule ^(public/404\.built|error/') }
      expect(Regexp.new(guard.split[1])).to match('error/400.shtml')
    end

    it 'has no ErrorDocument 400 line without the file' do
      HtaccessGenerator.generate
      expect(File.read(htaccess_path)).not_to match(/^ErrorDocument 400 /)
    end
  end

  describe 'under Apache with the page wired' do
    before { wire_site_400_page }

    it 'hands a browser request back: 200, Location, empty body, HTML' do
      status, headers, text = call(BAD_PATH, apache.merge(browser))
      expect(status).to eq(200)
      expect(headers['location']).to eq(handback)
      expect(headers['content-type']).to include('text/html')
      expect(text).to eq('')
    end

    it 'is not stored and varies with Accept, whichever answer it is' do
      [apache.merge(browser), apache].each do |env|
        _, headers, = call(BAD_PATH, env)
        expect(headers['cache-control']).to eq('no-store')
        expect(headers['vary'].to_s).to include('Accept')
      end
    end

    it 'does the same for HEAD' do
      status, headers, = call(BAD_PATH, apache.merge(browser), method: 'HEAD')
      expect(status).to eq(200)
      expect(headers['location']).to eq(handback)
    end

    it 'keeps the plain answer for a client that did not ask for a page' do
      expect_plain_bad_request(call(BAD_PATH, apache.merge('HTTP_ACCEPT' => '*/*')))
      expect_plain_bad_request(call(BAD_PATH, apache))
      expect_plain_bad_request(call(BAD_PATH, apache.merge('HTTP_ACCEPT' => 'application/json')))
    end

    it 'keeps the plain answer for a POST' do
      expect_plain_bad_request(call(BAD_PATH, apache.merge(browser), method: 'POST'))
    end

    it 'keeps the plain answer outside Apache' do
      expect_plain_bad_request(call(BAD_PATH, browser.merge('SERVER_SOFTWARE' => 'puma 6.4.0')))
    end

    it 'keeps the plain answer when the .htaccess has the error document but not the rule' do
      stale = File.readlines(htaccess_path).grep_v(/__v7cms_bad_request__/).join
      File.write(htaccess_path, stale)
      File.utime(Time.now + 60, Time.now + 60, htaccess_path)

      expect_plain_bad_request(call(BAD_PATH, apache.merge(browser)))
    end
  end

  it 'keeps the plain answer under Apache without the page' do
    HtaccessGenerator.generate
    expect_plain_bad_request(call(BAD_PATH, apache.merge(browser)))
  end

  it 'keeps the hand-back path out of reach of a redirect' do
    expect(V7CMS::Redirect::BAD_REQUEST_HANDBACK_PATH).to eq(V7CMS::Application::BAD_REQUEST_HANDBACK_PATH)
    expect(V7CMS::Redirect.new(short_path: handback, target_path: '/pages/about')).not_to be_valid
  end
end

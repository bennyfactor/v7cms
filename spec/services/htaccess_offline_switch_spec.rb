# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe HtaccessGenerator, '.generate' do # the offline switch
  let(:root) { Dir.mktmpdir('v7cms-htaccess-offline') }
  let(:condition) { 'RewriteCond %{DOCUMENT_ROOT}/offline.flag -f' }
  let(:rule) { 'RewriteRule ^ - [R=503,L,E=V7CMS_OFFLINE:1]' }

  before { allow(V7CMS).to receive(:project_root).and_return(root) }
  after { FileUtils.remove_entry(root) }

  def error_file(name)
    FileUtils.mkdir_p(File.join(root, 'error'))
    File.write(File.join(root, 'error', name), '<html>kept as it is</html>')
  end

  def lines
    V7CMS::Redirect.find_or_create_by!(short_path: '/old', target_path: '/pages/about')
    described_class.generate
    File.read(File.join(root, '.htaccess')).lines.map(&:chomp)
  end

  it 'answers 503 for everything but the error folder while the flag file exists' do
    generated = lines
    at = generated.index(condition)

    expect(generated[at, 3]).to eq([condition, 'RewriteCond %{REQUEST_URI} !^/error/', rule])
  end

  it 'comes before every other rewrite rule, so nothing is served while offline' do
    generated = lines
    first_rule = generated.index { |line| line.start_with?('RewriteRule ') }

    expect(generated[first_rule]).to eq(rule)
  end

  it 'sends Retry-After with the offline 503 only' do
    expect(lines).to include('Header always set Retry-After "3600" env=V7CMS_OFFLINE',
                             'Header always set Retry-After "3600" env=REDIRECT_V7CMS_OFFLINE')
  end

  it 'names no 503 page when the site has none' do
    expect(lines.grep(/\AErrorDocument 503 /)).to be_empty
  end

  it "uses the site's error/offline.html" do
    error_file('offline.html')
    expect(lines).to include('ErrorDocument 503 /error/offline.html')
  end

  it "prefers the site's error/503 page to offline.html" do
    error_file('offline.html')
    error_file('503.shtml')
    expect(lines).to include('ErrorDocument 503 /error/503.shtml')
    expect(lines).not_to include('ErrorDocument 503 /error/offline.html')
  end

  it 'lets Apache fetch either page past the later rules' do
    guard = lines.find { |line| line.start_with?('RewriteRule ^(public/404\.built|error/') }
    pattern = Regexp.new(guard.split[1])

    expect(pattern).to match('error/offline.html')
    expect(pattern).to match('error/503.shtml')
    expect(pattern).not_to match('error/offline.php')
  end
end

require 'spec_helper'
require 'tmpdir'

RSpec.describe HtaccessGenerator, '.generate' do
  let(:root) { Dir.mktmpdir('v7cms-htaccess') }

  before { allow(V7CMS).to receive(:project_root).and_return(root) }
  after { FileUtils.remove_entry(root) }

  def error_file(name, body = '<html>kept as it is</html>')
    FileUtils.mkdir_p(File.join(root, 'error'))
    File.write(File.join(root, 'error', name), body)
  end

  def error_documents
    described_class.generate
    File.read(File.join(root, '.htaccess')).lines.map(&:chomp).grep(/\AErrorDocument /)
  end

  it 'uses the pre-built not-found page when the site has no error pages of its own' do
    expect(error_documents).to eq(['ErrorDocument 404 /public/404.built'])
  end

  it "points Apache at each of the site's own error pages" do
    %w[401.shtml 403.shtml 404.shtml].each { |name| error_file(name) }

    expect(error_documents).to eq(['ErrorDocument 401 /error/401.shtml', 'ErrorDocument 403 /error/403.shtml',
                                   'ErrorDocument 404 /error/404.shtml',])
  end

  it 'keeps the pre-built not-found page when only other statuses have a page' do
    error_file('403.html')

    expect(error_documents).to eq(['ErrorDocument 403 /error/403.html', 'ErrorDocument 404 /public/404.built'])
  end

  it 'prefers .html, then .shtml, then .php, and covers 500' do
    %w[404.php 404.shtml 500.php].each { |name| error_file(name) }

    expect(error_documents).to eq(['ErrorDocument 404 /error/404.shtml', 'ErrorDocument 500 /error/500.php'])
  end

  it 'ignores other files in error/ and a directory with an error page name' do
    error_file('index.shtml')
    error_file('hotlinking.gif')
    FileUtils.mkdir_p(File.join(root, 'error', '403.html'))

    expect(error_documents).to eq(['ErrorDocument 404 /public/404.built'])
  end

  it 'never writes to or removes the error pages' do
    error_file('404.shtml', '<!--#echo var="SERVER_NAME" -->')
    before = File.stat(File.join(root, 'error', '404.shtml')).mtime

    described_class.generate

    expect(File.read(File.join(root, 'error', '404.shtml'))).to eq('<!--#echo var="SERVER_NAME" -->')
    expect(File.stat(File.join(root, 'error', '404.shtml')).mtime).to eq(before)
  end

  it 'leaves no placeholder in the generated file and puts the lines after RewriteEngine On' do
    described_class.generate
    lines = File.read(File.join(root, '.htaccess')).lines.map(&:chomp)

    expect(lines.join("\n")).not_to include('{{ERROR_DOCUMENTS}}')
    expect(lines.index('ErrorDocument 404 /public/404.built')).to be > lines.index('RewriteEngine On')
  end

  describe 'the path the app hands a 401 back to' do
    let(:path) { V7CMS::Application::UNAUTHORIZED_HANDBACK_PATH.delete_prefix('/') }
    let(:rule) { "RewriteRule ^#{path}/?$ - [R=401,L]" }

    def generated_lines
      V7CMS::Redirect.create!(short_path: '/old', target_path: '/pages/about')
      described_class.generate
      File.read(File.join(root, '.htaccess')).lines.map(&:strip)
    end

    it 'is the same in the app and in the redirect model, and differs from the 404 path' do
      expect(V7CMS::Redirect::UNAUTHORIZED_HANDBACK_PATH).to eq(V7CMS::Application::UNAUTHORIZED_HANDBACK_PATH)
      expect(V7CMS::Application::UNAUTHORIZED_HANDBACK_PATH).not_to eq(V7CMS::Application::NOT_FOUND_HANDBACK_PATH)
    end

    it 'is answered 401 before the redirects and the rule that sends requests to the app' do
      lines = generated_lines
      later = ['RewriteRule ^old/?$ /pages/about [R=301,L]', 'RewriteRule ^(.+)$ /public/$1 [L]',
               'RewriteRule ^(.*)$ /index.fcgi/$1 [QSA,E=is_fcgi_request:1,L]',]

      expect(lines.index(rule)).not_to be_nil
      expect(later.map { |line| lines.index(line) }).to all(be > lines.index(rule))
    end

    it 'is matched by no rewrite rule before the one that reserves it' do
      rules = generated_lines.grep(/\ARewriteRule /)
      rules.first(rules.index(rule)).each do |line|
        pattern = line.split[1]
        expect(path).not_to match(Regexp.new(pattern)), line unless ['.*', '^'].include?(pattern) # conditional rules
      end
    end

    it 'cannot be the source of a custom redirect' do
      [V7CMS::Application::UNAUTHORIZED_HANDBACK_PATH, "#{V7CMS::Application::UNAUTHORIZED_HANDBACK_PATH}/x"].each do |short|
        expect(V7CMS::Redirect.new(short_path: short, target_path: '/pages/about')).not_to be_valid
      end
    end
  end

  describe 'the path the app hands a 404 back to' do
    let(:path) { V7CMS::Application::NOT_FOUND_HANDBACK_PATH.delete_prefix('/') }
    let(:reserve_rule) { "RewriteRule ^#{path}/?$ - [R=404,L]" }

    def generated_lines
      V7CMS::Redirect.create!(short_path: '/old', target_path: '/pages/about')
      described_class.generate
      File.read(File.join(root, '.htaccess')).lines.map(&:strip)
    end

    it 'is the same in the app and in the redirect model' do
      expect(V7CMS::Redirect::NOT_FOUND_HANDBACK_PATH).to eq(V7CMS::Application::NOT_FOUND_HANDBACK_PATH)
    end

    it 'is answered 404 before the redirects and every rule that serves a file or the app' do
      lines = generated_lines
      reserve = lines.index(reserve_rule)
      later = ['RewriteRule ^old/?$ /pages/about [R=301,L]', 'RewriteRule ^(.+)$ /public/$1 [L]',
               'RewriteRule ^(.*)$ /index.fcgi/$1 [QSA,E=is_fcgi_request:1,L]',]

      expect(reserve).not_to be_nil
      expect(later.map { |rule| lines.index(rule) }).to all(be > reserve)
    end

    it 'is matched by no rewrite rule before the one that reserves it' do
      rules = generated_lines.grep(/\ARewriteRule /)
      # These only apply after a RewriteCond: the OAuth path and the offline switch.
      guarded = ['.*', '^']

      rules.first(rules.index(reserve_rule)).each do |rule|
        pattern = rule.split[1]
        expect(path).not_to match(Regexp.new(pattern)), rule unless guarded.include?(pattern)
      end
    end

    it 'cannot be the source of a custom redirect' do
      [V7CMS::Application::NOT_FOUND_HANDBACK_PATH, "#{V7CMS::Application::NOT_FOUND_HANDBACK_PATH}/x"].each do |short|
        expect(V7CMS::Redirect.new(short_path: short, target_path: '/pages/about')).not_to be_valid
      end
    end
  end
end

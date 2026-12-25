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
    error_file('offline.html')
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
end

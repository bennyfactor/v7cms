# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe V7CMS::OfflineSwitch do
  subject(:switch) { described_class.new(project_root: root) }

  let(:root) { Dir.mktmpdir('v7cms-offline') }
  let(:flag) { File.join(root, 'offline.flag') }

  after { FileUtils.remove_entry(root) }

  def write_htaccess(text)
    File.write(File.join(root, '.htaccess'), text)
  end

  it 'is online when there is no flag file' do
    expect(switch).not_to be_offline
  end

  it 'takes the site offline by creating the flag file, and says when' do
    switch.offline!
    expect(File.file?(flag)).to be(true)
    expect(switch).to be_offline
    expect(File.read(flag)).to match(/\Aoffline since \d{4}-\d\d-\d\dT/)
  end

  it 'keeps the first time when taken offline twice' do
    switch.offline!
    first = File.read(flag)
    switch.offline!
    expect(File.read(flag)).to eq(first)
  end

  it 'brings the site back by removing the flag file' do
    switch.offline!
    switch.online!
    expect(File.exist?(flag)).to be(false)
    expect(switch).not_to be_offline
  end

  it 'does nothing when brought back while already online' do
    expect { switch.online! }.not_to raise_error
  end

  describe '#wired?' do
    it 'is false without a .htaccess' do
      expect(switch).not_to be_wired
    end

    it 'is false for a .htaccess from before the switch' do
      write_htaccess("RewriteEngine On\n")
      expect(switch).not_to be_wired
    end

    it 'is true for a generated .htaccess' do
      allow(V7CMS).to receive(:project_root).and_return(root)
      HtaccessGenerator.generate
      expect(switch).to be_wired
    end

    it 'is false when the condition is there but its rule is missing or commented out' do
      write_htaccess("RewriteCond %{DOCUMENT_ROOT}/offline.flag -f\n# RewriteRule ^ - [R=503,L]\nRewriteRule ^x$ - [L]\n")
      expect(switch).not_to be_wired
      write_htaccess("RewriteCond %{DOCUMENT_ROOT}/offline.flag -f\n")
      expect(switch).not_to be_wired
    end

    it 'is true for an indented block with a second condition' do
      write_htaccess("  RewriteCond %{DOCUMENT_ROOT}/offline.flag -f\n  RewriteCond %{REQUEST_URI} !^/error/\n  RewriteRule ^ - [R=503,L]\n")
      expect(switch).to be_wired
    end

    it 'ignores the rule when it is commented out' do
      write_htaccess("# RewriteCond %{DOCUMENT_ROOT}/offline.flag -f\n")
      expect(switch).not_to be_wired
    end
  end
end

# frozen_string_literal: true

require 'spec_helper'
require 'rake'
require 'tmpdir'
require 'open3'

RSpec.describe V7CMS::EntryScript do
  let(:root) { Dir.mktmpdir('v7cms_entry_script') }
  let(:target) { File.join(root, 'index.fcgi') }
  let(:template_path) { File.join(V7CMS.gem_root, 'lib/v7cms/templates/index.fcgi') }
  let(:template) { File.read(template_path) }
  let(:script) { described_class.new(project_root: root) }

  after { FileUtils.rm_rf(root) }

  def old_script(first_line, number: 1)
    marker = number ? "# v7cms-entry-script: #{number}\n" : ''
    "#{first_line}\n# frozen_string_literal: true\n#{marker}puts 'old'\n"
  end

  describe 'the template' do
    it 'is valid Ruby' do
      _out, err, status = Open3.capture3(RbConfig.ruby, '-c', template_path)

      expect(status).to be_success, err
    end

    it 'carries an entry script number near the top' do
      expect(template.lines.first(6).join).to match(/^# v7cms-entry-script: \d+$/)
      expect(described_class.number(template)).to be >= 2
    end

    it 'runs V7CMS::FastCGI and no longer requires Rack\'s handler first' do
      expect(template).to include('V7CMS::FastCGI.run(rack_app)', 'V7CMS::FastCGI.app_from(parsed)')
      expect(template.index('V7CMS::FastCGI.run')).to be < template.index("require 'rack/handler/fastcgi'")
    end

    it 'handles both shapes parse_file returns' do
      expect(template).to include('parsed.is_a?(Array) ? parsed.first : parsed')
    end
  end

  describe '.number' do
    it 'reads the marker, and is nil without one' do
      expect(described_class.number("#!x\n# v7cms-entry-script: 7\n")).to eq(7)
      expect(described_class.number("#!x\nputs 1\n")).to be_nil
    end
  end

  describe '#refresh' do
    it 'creates the file from the template when there is none' do
      result = script.refresh

      expect(result).to include('Created').and include(target)
      expect(File.read(target)).to eq(template)
    end

    it 'keeps the shebang of the existing file' do
      shebang = '#!/home/site/.rbenv/versions/3.4.13/bin/ruby'
      File.write(target, old_script(shebang))

      result = script.refresh

      expect(File.read(target)).to eq(template.sub(/\A[^\n]*/, shebang))
      expect(File.read(target).lines.first).to eq("#{shebang}\n")
      expect(result).to include('Updated').and include('1').and include(described_class.number(template).to_s)
    end

    it 'uses the template\'s own first line when the old file has no shebang' do
      File.write(target, old_script('# not a shebang', number: nil))

      result = script.refresh

      expect(File.read(target)).to eq(template)
      expect(result).to include('Updated').and include('none')
    end

    it 'writes mode 0755' do
      File.write(target, old_script('#!/usr/bin/ruby'))
      File.chmod(0o600, target)
      script.refresh

      expect(File.stat(target).mode & 0o777).to eq(0o755)
      FileUtils.rm_f(target)
      script.refresh
      expect(File.stat(target).mode & 0o777).to eq(0o755)
    end

    it 'does nothing and says so when the file is already what would be written' do
      script.refresh
      before = File.stat(target).mtime
      File.utime(before - 100, before - 100, target)
      mtime = File.stat(target).mtime

      expect(script.refresh).to include('already current')
      expect(File.stat(target).mtime).to eq(mtime)
      expect(Dir.children(root)).to eq(['index.fcgi'])
    end

    it 'writes a temporary file in the same directory and renames it into place' do
      File.write(target, old_script('#!/usr/bin/ruby'))
      content_at_rename = nil
      allow(File).to receive(:rename).and_wrap_original do |original, from, to|
        content_at_rename = File.read(to)
        expect(File.dirname(from)).to eq(File.dirname(to))
        expect(File.read(from)).to include('V7CMS::FastCGI.run')
        original.call(from, to)
      end

      script.refresh

      expect(content_at_rename).to include("puts 'old'")
      expect(File.read(target)).to include('V7CMS::FastCGI.run')
      expect(Dir.children(root)).to eq(['index.fcgi'])
    end

    it 'leaves the old file and no temporary file when the write fails' do
      File.write(target, old_script('#!/usr/bin/ruby'))
      allow(File).to receive(:rename).and_raise(Errno::EACCES)

      expect { script.refresh }.to raise_error(Errno::EACCES)
      expect(File.read(target)).to include("puts 'old'")
      expect(Dir.children(root)).to eq(['index.fcgi'])
    end
  end

  describe '#outdated?' do
    it 'is true when the existing file has an older or no marker' do
      File.write(target, old_script('#!/usr/bin/ruby', number: 1))
      expect(script).to be_outdated
      File.write(target, old_script('#!/usr/bin/ruby', number: nil))
      expect(script).to be_outdated
    end

    it 'is false when current, newer, or missing' do
      expect(script).not_to be_outdated
      File.write(target, old_script('#!/usr/bin/ruby', number: 999))
      expect(script).not_to be_outdated
      script.refresh
      File.write(target, old_script('#!/usr/bin/ruby', number: described_class.number(template)))
      expect(script).not_to be_outdated
    end
  end

  describe 'the rake tasks' do
    around do |example|
      original = Rake.application
      Rake.application = Rake::Application.new
      load File.join(V7CMS.gem_root, 'lib/v7cms/tasks/v7cms.rake')
      example.run
    ensure
      Rake.application = original
    end

    before do
      allow(V7CMS).to receive(:project_root).and_return(root)
      stub_const('ENV', ENV.to_h.merge('PROJECT_ROOT' => root))
    end

    def run_task(name)
      Rake::Task[name].reenable
      Rake::Task[name].invoke
    end

    it 'v7cms:fcgi creates, then reports already current' do
      expect { run_task('v7cms:fcgi') }.to output(/Created/).to_stdout
      expect(File.read(target)).to eq(template)
      expect { run_task('v7cms:fcgi') }.to output(/already current/).to_stdout
    end

    it 'v7cms:fcgi tells what changed and keeps the shebang' do
      File.write(target, old_script('#!/opt/ruby'))

      expect { run_task('v7cms:fcgi') }.to output(/Updated.*none|Updated.*1/m).to_stdout
      expect(File.read(target).lines.first).to eq("#!/opt/ruby\n")
    end

    it 'v7cms:setup skips an existing out-of-date index.fcgi and says to run v7cms:fcgi' do
      File.write(target, old_script('#!/opt/ruby'))

      expect { run_task('v7cms:setup') }.to output(/Skipped.*index\.fcgi.*\n.*rake v7cms:fcgi/).to_stdout
      expect(File.read(target)).to include("puts 'old'")
    end

    it 'v7cms:setup does not mention v7cms:fcgi for a current index.fcgi' do
      script.refresh

      expect { run_task('v7cms:setup') }.not_to output(/rake v7cms:fcgi/).to_stdout
    end
  end
end

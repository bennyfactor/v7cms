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
      renames = []
      allow(File).to receive(:rename).and_wrap_original do |original, from, to|
        renames << to
        expect(File.dirname(from)).to eq(File.dirname(to))
        if to == target
          content_at_rename = File.read(to)
          expect(File.read(from)).to include('V7CMS::FastCGI.run')
        end
        original.call(from, to)
      end

      script.refresh

      expect(renames).to eq([File.join(root, 'index.fcgi.bak'), target])
      expect(content_at_rename).to include("puts 'old'")
      expect(Dir.children(root)).to contain_exactly('index.fcgi', 'index.fcgi.bak')
    end

    it 'saves the old file beside it as index.fcgi.bak, without execute bits, and says so' do
      File.write(target, old_script('#!/home/site/ruby'))
      File.chmod(0o755, target)

      result = script.refresh

      backup = File.join(root, 'index.fcgi.bak')
      expect(File.read(backup)).to eq(old_script('#!/home/site/ruby'))
      expect(File.stat(backup).mode & 0o777).to eq(0o644)
      expect(result).to include('Updated').and include("was saved as #{backup}").and include('mode 0644')
    end

    umasks = [0o077, 0o000].freeze
    { 0o755 => 0o644, 0o700 => 0o600, 0o600 => 0o600, 0o750 => 0o640 }.each do |original, expected|
      umasks.each do |umask|
        it format('gives the copy of a %<o>04o original mode %<e>04o under umask %<u>04o', o: original, e: expected, u: umask) do
          File.write(target, old_script('#!/opt/ruby'))
          File.chmod(original, target)
          previous = File.umask(umask)
          begin
            result = script.refresh
          ensure
            File.umask(previous)
          end

          expect(File.stat(File.join(root, 'index.fcgi.bak')).mode & 0o7777).to eq(expected)
          expect(result).to include(format('mode %04o', expected))
        end
      end
    end

    it 'overwrites an older copy, and gives it the original\'s permissions, not the older copy\'s' do
      File.write(File.join(root, 'index.fcgi.bak'), 'much older')
      File.chmod(0o666, File.join(root, 'index.fcgi.bak'))
      File.write(target, old_script('#!/opt/ruby'))
      File.chmod(0o700, target)
      script.refresh

      expect(File.read(File.join(root, 'index.fcgi.bak'))).to eq(old_script('#!/opt/ruby'))
      expect(File.stat(File.join(root, 'index.fcgi.bak')).mode & 0o777).to eq(0o600)
    end

    it 'does not write through a symbolic link that stands where the copy goes' do
      elsewhere = File.join(root, 'elsewhere')
      File.write(elsewhere, 'keep me')
      File.symlink(elsewhere, File.join(root, 'index.fcgi.bak'))
      File.write(target, old_script('#!/opt/ruby'))
      script.refresh

      expect(File.read(elsewhere)).to eq('keep me')
      expect(File.read(File.join(root, 'index.fcgi.bak'))).to eq(old_script('#!/opt/ruby'))
    end

    it 'makes no copy when it creates the file or when the file is already current' do
      script.refresh
      script.refresh

      expect(Dir.children(root)).to eq(['index.fcgi'])
    end

    it 'does not replace the file when the copy cannot be saved' do
      File.write(target, old_script('#!/opt/ruby'))
      Dir.mkdir(File.join(root, 'index.fcgi.bak'))

      expect { script.refresh }.to raise_error(SystemCallError)
      expect(File.read(target)).to include("puts 'old'")
    end

    describe 'saving the old file' do
      def backup
        File.join(root, 'index.fcgi.bak')
      end

      def original
        old_script('#!/opt/ruby')
      end

      before do
        File.write(target, original)
        File.chmod(0o750, target)
      end

      # Runs the block (given the new file's path) for each file opened at a staging name.
      def on_staging_file
        allow(File).to receive(:open).and_wrap_original do |open, name, *args, &block|
          file = open.call(name, *args, &block)
          yield file, name if block.nil? && File.basename(name).start_with?('.index.fcgi.bak.')
          file
        end
      end

      def staging_names
        Dir.children(root).grep(/\A\.index\.fcgi\.bak\./)
      end

      it 'keeps the previous copy byte for byte, and leaves no staging file, when writing the new one fails' do
        File.binwrite(backup, "previous \xFF copy".b)
        on_staging_file do |file, _name|
          allow(file).to receive(:write) do
            file.syswrite('par')
            raise Errno::ENOSPC
          end
        end

        expect { script.refresh }.to raise_error(Errno::ENOSPC)

        expect(File.binread(backup)).to eq("previous \xFF copy".b)
        expect(staging_names).to be_empty
        expect(File.read(target)).to eq(original)
        expect(Dir.children(root)).to contain_exactly('index.fcgi', 'index.fcgi.bak')
      end

      it 'creates the staging file with mode 0600 whatever the umask' do
        modes = []
        on_staging_file { |_file, name| modes << (File.stat(name).mode & 0o777) }
        previous = File.umask(0o000)
        begin
          script.refresh
        ensure
          File.umask(previous)
        end

        expect(modes).to eq([0o600])
        expect(File.stat(backup).mode & 0o777).to eq(0o640)
      end

      it 'sets the group of the staging file to the original\'s before any content is written' do
        gid = File.stat(target).gid
        seen = []
        allow(File).to receive(:chown).and_wrap_original do |chown, *args|
          seen << [args, File.size(args.last), File.stat(args.last).mode & 0o777]
          chown.call(*args)
        end

        script.refresh

        expect(seen.map(&:first)).to include([nil, gid, seen.first.first.last])
        expect(seen.first[1]).to eq(0)
        expect(seen.first[2]).to eq(0o600)
        expect(File.basename(seen.first.first.last)).to start_with('.index.fcgi.bak.')
        expect(File.read(backup)).to eq(original)
      end

      context 'when the old script belongs to someone else (the task is run by another account)' do
        # Makes the old script look as if another account owns it; returns that
        # account's [uid, gid].
        def owned_by_someone_else
          real = File.stat(target)
          other = instance_double(File::Stat, mode: real.mode, gid: real.gid + 1, uid: real.uid + 1)
          allow(File).to receive(:stat).and_call_original
          allow(File).to receive(:stat).with(target).and_return(other)
          [other.uid, other.gid]
        end

        before { owned_by_someone_else }

        it 'gives the new script the old owner and group before anything is replaced' do
          uid, gid = owned_by_someone_else
          calls = []
          allow(File).to receive(:chown) do |*ids, name|
            stem = File.basename(name).sub(/\.[0-9a-f]{32}\.tmp\z/, '')
            calls << [*ids, stem, File.read(target) == original, File.exist?(backup)]
            1
          end

          script.refresh

          expect(calls.first).to eq([uid, gid, '.index.fcgi', true, false])
        end

        it 'stops, changing nothing, when the owner cannot be kept' do
          allow(File).to receive(:chown).and_raise(Errno::EPERM)

          expect { script.refresh }.to raise_error(V7CMS::EntryScript::Error, a_string_including('owner', 'Nothing was changed'))

          expect(File.read(target)).to eq(original)
          expect(Dir.children(root)).to contain_exactly('index.fcgi')
        end
      end

      it 'does not change ownership when the new script already has the old owner and group' do
        expect(File).not_to receive(:chown).with(kind_of(Integer), kind_of(Integer), a_string_matching(/\.index\.fcgi\.[0-9a-f]+\.tmp\z/))

        script.refresh
      end

      context 'when the group cannot be set' do
        before do
          File.binwrite(backup, 'previous copy')
          allow(File).to receive(:chown).and_raise(Errno::EPERM)
        end

        it 'stops, changing nothing, when it differs from the original\'s' do
          real = File.stat(target)
          other = instance_double(File::Stat, mode: real.mode, gid: real.gid + 1, uid: real.uid)
          allow(File).to receive(:stat).and_call_original
          allow(File).to receive(:stat).with(target).and_return(other)

          expect { script.refresh }.to raise_error(V7CMS::EntryScript::Error, a_string_including('group', 'Nothing was changed'))

          expect(File.read(backup)).to eq('previous copy')
          expect(File.read(target)).to eq(original)
          expect(Dir.children(root)).to contain_exactly('index.fcgi', 'index.fcgi.bak')
        end

        it 'carries on when it already matches the original\'s' do
          result = script.refresh

          expect(File.read(backup)).to eq(original)
          expect(File.read(target)).to include('V7CMS::FastCGI.run')
          expect(result).to include('was saved as')
          expect(Dir.children(root)).to contain_exactly('index.fcgi', 'index.fcgi.bak')
        end
      end

      it 'replaces a symbolic link at the copy\'s name, never writing through it' do
        elsewhere = File.join(root, 'elsewhere')
        File.write(elsewhere, 'keep me')
        File.symlink(elsewhere, backup)

        script.refresh

        expect(File.symlink?(backup)).to be(false)
        expect(File.read(backup)).to eq(original)
        expect(File.read(elsewhere)).to eq('keep me')
      end

      it 'does not remove a file it did not create at the staging name' do
        allow(SecureRandom).to receive(:hex).and_return('first', 'fixed')
        File.write(File.join(root, '.index.fcgi.bak.fixed.tmp'), 'not mine')

        expect { script.refresh }.to raise_error(V7CMS::EntryScript::Error, a_string_including('temporary'))

        expect(File.read(File.join(root, '.index.fcgi.bak.fixed.tmp'))).to eq('not mine')
        expect(File.read(target)).to eq(original)
        expect(Dir.children(root)).to contain_exactly('index.fcgi', '.index.fcgi.bak.fixed.tmp')
      end
    end

    it 'strips a UTF-8 byte order mark before the shebang, keeps the shebang and does not write the mark back' do
      File.binwrite(target, "\xEF\xBB\xBF#!/home/site/ruby\n# v7cms-entry-script: 1\nputs 'old'\n")

      result = script.refresh

      expect(File.binread(target)).to eq(template.sub(/\A[^\n]*/, '#!/home/site/ruby').b)
      expect(File.binread(target)).not_to start_with("\xEF\xBB\xBF".b)
      expect(result).to include('Updated').and include('1')
      expect(File.binread(File.join(root, 'index.fcgi.bak'))).to start_with("\xEF\xBB\xBF#!".b)
    end

    it 'replaces a current script that only has a byte order mark' do
      File.binwrite(target, "\xEF\xBB\xBF".b + template.b)

      expect(script.refresh).to include('Updated')
      expect(File.binread(target)).to eq(template.b)
    end

    it 'fixes the mode of a current file, and says it did' do
      script.refresh
      File.chmod(0o644, target)

      result = script.refresh

      expect(result).to include('already current').and include('0644').and include('0755')
      expect(File.stat(target).mode & 0o777).to eq(0o755)
      expect(Dir.children(root)).to eq(['index.fcgi'])
    end

    it 'does not mention the mode of a current file that is already 0755' do
      script.refresh

      expect(script.refresh).not_to include('mode')
    end

    it 'treats a file that is not valid UTF-8 as having no marker, and replaces it' do
      binary = "\xFF\xFE\x00garbage \xC3\x28\n# v7cms-entry-script: 99\n".b
      File.binwrite(target, binary)

      result = nil
      expect { result = script.refresh }.not_to raise_error

      expect(File.binread(target)).to eq(template.b)
      expect(File.binread(File.join(root, 'index.fcgi.bak'))).to eq(binary)
      expect(result).to include('Updated').and include('none')
    end

    it 'keeps a plain shebang first line of a file that is otherwise not valid UTF-8' do
      File.binwrite(target, "#!/opt/ruby\n\xFF\xFE garbage\n".b)

      script.refresh

      expect(File.read(target).lines.first).to eq("#!/opt/ruby\n")
    end

    describe 'the temporary file' do
      def victim
        File.join(root, 'victim')
      end

      before do
        File.write(target, old_script('#!/opt/ruby'))
        File.write(victim, 'keep me')
        File.chmod(0o600, victim)
      end

      def plant_link(name)
        File.symlink(victim, File.join(root, ".index.fcgi.#{name}.tmp"))
      end

      it 'has a name made of SecureRandom.hex' do
        names = []
        allow(SecureRandom).to receive(:hex).and_return('0123456789abcdef0123456789abcdef', 'fedcba9876543210fedcba9876543210')
        allow(File).to receive(:rename).and_wrap_original do |original, from, to|
          names << File.basename(from) if to == target
          original.call(from, to)
        end
        script.refresh

        expect(names).to eq(['.index.fcgi.0123456789abcdef0123456789abcdef.tmp'])
      end

      it 'has a name in the shape of a random hexadecimal token' do
        names = []
        allow(File).to receive(:rename).and_wrap_original do |original, from, to|
          names << File.basename(from) if to == target
          original.call(from, to)
        end
        script.refresh

        expect(names.first).to match(/\A\.index\.fcgi\.[0-9a-f]{16,}\.tmp\z/)
      end

      it 'never writes through a symbolic link planted at the name, and uses another name' do
        allow(SecureRandom).to receive(:hex).and_return('fixed', 'second')
        plant_link('fixed')

        script.refresh

        expect(File.read(victim)).to eq('keep me')
        expect(File.stat(victim).mode & 0o777).to eq(0o600)
        expect(File.read(target)).to include('V7CMS::FastCGI.run')
        expect(File.symlink?(File.join(root, '.index.fcgi.fixed.tmp'))).to be(true)
        expect(Dir.children(root)).to contain_exactly('index.fcgi', 'index.fcgi.bak', 'victim', '.index.fcgi.fixed.tmp')
      end

      it 'fails cleanly, changing nothing, when every name it tries is taken' do
        allow(SecureRandom).to receive(:hex).and_return('fixed')
        plant_link('fixed')

        expect { script.refresh }.to raise_error(V7CMS::EntryScript::Error, a_string_including('temporary'))

        expect(File.read(victim)).to eq('keep me')
        expect(File.stat(victim).mode & 0o777).to eq(0o600)
        expect(File.read(target)).to eq(old_script('#!/opt/ruby'))
        expect(Dir.children(root)).to contain_exactly('index.fcgi', 'victim', '.index.fcgi.fixed.tmp')
      end

      it 'does not remove a file it did not create when the write fails' do
        allow(SecureRandom).to receive(:hex).and_return('fixed')
        File.write(File.join(root, '.index.fcgi.fixed.tmp'), 'not mine')
        expect { script.refresh }.to raise_error(V7CMS::EntryScript::Error)

        expect(File.read(File.join(root, '.index.fcgi.fixed.tmp'))).to eq('not mine')
      end

      it 'is mode 0755 whatever the umask, and is gone after the rename' do
        previous = File.umask(0o077)
        begin
          script.refresh
        ensure
          File.umask(previous)
        end

        expect(File.stat(target).mode & 0o777).to eq(0o755)
        expect(Dir.children(root)).to contain_exactly('index.fcgi', 'index.fcgi.bak', 'victim')
      end

      it 'is removed when it cannot be renamed into place, leaving the saved copy' do
        allow(File).to receive(:rename).and_wrap_original do |original, from, to|
          raise Errno::EACCES if to == target

          original.call(from, to)
        end

        expect { script.refresh }.to raise_error(Errno::EACCES)
        expect(File.read(target)).to eq(old_script('#!/opt/ruby'))
        expect(Dir.children(root)).to contain_exactly('index.fcgi', 'index.fcgi.bak', 'victim')
      end

      it 'is removed when nothing can be renamed' do
        allow(File).to receive(:rename).and_raise(Errno::EACCES)

        expect { script.refresh }.to raise_error(Errno::EACCES)
        expect(Dir.children(root)).to contain_exactly('index.fcgi', 'victim')
      end
    end

    it 'refuses when index.fcgi is a symbolic link, and changes nothing' do
      real = File.join(root, 'real.fcgi')
      File.write(real, old_script('#!/opt/ruby'))
      File.symlink(real, target)

      expect { script.refresh }.to raise_error(V7CMS::EntryScript::Error, a_string_including('symbolic link', 'yourself'))
      expect(File.symlink?(target)).to be(true)
      expect(File.read(real)).to eq(old_script('#!/opt/ruby'))
      expect(Dir.children(root)).to contain_exactly('index.fcgi', 'real.fcgi')
    end

    it 'refuses a dangling symbolic link too' do
      File.symlink(File.join(root, 'missing'), target)

      expect { script.refresh }.to raise_error(V7CMS::EntryScript::Error)
      expect(Dir.children(root)).to eq(['index.fcgi'])
    end

    it 'leaves the old file and no temporary file when the write fails' do
      File.write(target, old_script('#!/usr/bin/ruby'))
      allow(File).to receive(:rename).and_raise(Errno::EACCES)

      expect { script.refresh }.to raise_error(Errno::EACCES)
      expect(File.read(target)).to include("puts 'old'")
      expect(Dir.children(root)).not_to include(a_string_including('.tmp'))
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

    it 'v7cms:fcgi uses the project root v7cms:htaccess uses, whatever PROJECT_ROOT says' do
      other = Dir.mktmpdir('v7cms_other_root')
      stub_const('ENV', ENV.to_h.merge('PROJECT_ROOT' => other))

      expect { run_task('v7cms:fcgi') }.to output(include(target)).to_stdout
      expect(File).to exist(target)
      expect(Dir.children(other)).to be_empty
    ensure
      FileUtils.rm_rf(other)
    end

    it 'v7cms:fcgi stops with the reason when index.fcgi is a symbolic link' do
      File.write(File.join(root, 'real.fcgi'), old_script('#!/opt/ruby'))
      File.symlink(File.join(root, 'real.fcgi'), target)

      expect { run_task('v7cms:fcgi') }.to raise_error(SystemExit).and output(/symbolic link/).to_stderr
      expect(File.read(File.join(root, 'real.fcgi'))).to eq(old_script('#!/opt/ruby'))
    end

    it 'v7cms:fcgi says where the old file was saved' do
      File.write(target, old_script('#!/opt/ruby'))

      expect { run_task('v7cms:fcgi') }.to output(/index\.fcgi\.bak/).to_stdout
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

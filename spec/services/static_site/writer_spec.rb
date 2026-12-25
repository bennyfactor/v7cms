# frozen_string_literal: true

require 'spec_helper'

RSpec.describe V7CMS::StaticSite::Writer do
  let(:root) { V7CMS::StaticSite.root }

  describe '.write' do
    it 'creates directories and writes the body' do
      described_class.write('posts/hello/index.html', '<p>hi</p>')

      expect(File.read(File.join(root, 'posts/hello/index.html'))).to eq('<p>hi</p>')
    end

    it 'replaces an existing file and leaves no temporary files' do
      described_class.write('posts/hello/index.html', 'one')
      described_class.write('posts/hello/index.html', 'two')

      expect(File.read(File.join(root, 'posts/hello/index.html'))).to eq('two')
      expect(Dir.children(File.join(root, 'posts/hello'))).to eq(['index.html'])
    end

    it 'refuses a path that escapes the root' do
      expect { described_class.write('posts/../../evil/index.html', 'x') }
        .to raise_error(described_class::UnsafePath)
      expect(File.exist?(File.expand_path('../evil/index.html', root))).to be(false)
    end

    it 'uses a different temporary file name for every write' do
      sources = []
      allow(File).to receive(:rename).and_wrap_original do |original, source, dest|
        sources << source
        original.call(source, dest)
      end

      2.times { described_class.write('posts/hello/index.html', 'x') }

      expect(sources.uniq.size).to eq(2)
    end

    it 'never publishes a partial file when two threads write the same page' do
      bodies = [('a' * 2_000_000), ('b' * 2_000_000)]
      dir = File.join(root, 'posts/race')
      path = File.join(dir, 'index.html')

      threads = bodies.map do |body|
        Thread.new { 30.times { described_class.write('posts/race/index.html', body) } }
      end
      threads.each(&:join)

      expect(bodies).to include(File.read(path))
      expect(Dir.children(dir)).to eq(['index.html'])
    end

    it 'does not follow a symlink planted at the temporary path' do
      victim = File.join(Dir.mktmpdir('v7cms_victim'), 'victim')
      File.write(victim, 'original')
      FileUtils.mkdir_p(File.join(root, 'posts/hello'))
      planted = File.join(root, 'posts/hello/index.html.tmp-fixed')
      File.symlink(victim, planted)
      allow(SecureRandom).to receive(:hex).and_return('fixed')

      expect { described_class.write('posts/hello/index.html', 'new') }
        .to raise_error(Errno::EEXIST)
      expect(File.read(victim)).to eq('original')
      expect(File.symlink?(planted)).to be(true)
    ensure
      FileUtils.rm_rf(File.dirname(victim))
    end

    it 'refuses a path containing a NUL byte' do
      expect { described_class.write("posts/a\0b/index.html", 'x') }
        .to raise_error(described_class::UnsafePath)
    end

    it 'writes the root index.html' do
      described_class.write('index.html', 'home')

      expect(File.read(File.join(root, 'index.html'))).to eq('home')
      expect(Dir.children(root)).to eq(['index.html'])
    end

    it 'refuses to write outside the files and directories the builder owns' do
      ['admin/index.html', 'js/x.js', 'css/x.css', 'other.html', '../index.html', 'index.html/x', './other.html'].each do |path|
        expect { described_class.write(path, 'x') }.to raise_error(described_class::UnsafePath), "expected #{path} refused"
      end
      expect(Dir.children(root)).to be_empty
    end

    it 'refuses to delete outside the files and directories the builder owns' do
      FileUtils.mkdir_p(File.join(root, 'admin'))
      File.write(File.join(root, 'admin/index.html'), 'keep')
      File.write(File.join(root, 'other.html'), 'keep')

      expect { described_class.delete('admin/index.html') }.to raise_error(described_class::UnsafePath)
      expect { described_class.delete('other.html') }.to raise_error(described_class::UnsafePath)
      expect(File.exist?(File.join(root, 'admin/index.html'))).to be(true)
      expect(File.exist?(File.join(root, 'other.html'))).to be(true)
    end

    it 'refuses index.html when it is a symlink' do
      victim = File.join(Dir.mktmpdir('v7cms_victim'), 'victim')
      File.write(victim, 'original')
      File.symlink(victim, File.join(root, 'index.html'))

      expect { described_class.write('index.html', 'new') }.to raise_error(described_class::UnsafePath)
      expect { described_class.delete('index.html') }.to raise_error(described_class::UnsafePath)
      expect(File.read(victim)).to eq('original')
    ensure
      FileUtils.rm_rf(File.dirname(victim))
    end

    it 'refuses a traversal path that resolves to the home page' do
      %w[posts/../index.html pages/x/../../index.html ./index.html].each do |path|
        expect { described_class.write(path, 'x') }.to raise_error(described_class::UnsafePath), "expected write(#{path}) refused"
        expect { described_class.delete(path) }.to raise_error(described_class::UnsafePath), "expected delete(#{path}) refused"
      end
    end

    it 'writes and deletes 404.built at the root' do
      described_class.write('404.built', 'missing')

      expect(File.read(File.join(root, '404.built'))).to eq('missing')
      described_class.delete('404.built')
      expect(File.exist?(File.join(root, '404.built'))).to be(false)
      expect(Dir.exist?(root)).to be(true)
    end

    it 'refuses a traversal path that resolves to 404.built, and near-miss names' do
      %w[posts/../404.built pages/x/../../404.built ./404.built feed/../404.built].each do |path|
        expect { described_class.write(path, 'x') }.to raise_error(described_class::UnsafePath), "expected write(#{path}) refused"
        expect { described_class.delete(path) }.to raise_error(described_class::UnsafePath), "expected delete(#{path}) refused"
      end
      %w[404 404.htm 404.html 404.built/x 404.built.tmp feed/404.built].each do |path|
        expect { described_class.write(path, 'x') }.to raise_error(described_class::UnsafePath), "expected write(#{path}) refused"
      end
    end

    it 'refuses 404.built when it is a symlink' do
      victim_dir = Dir.mktmpdir('v7cms_victim')
      File.write(File.join(victim_dir, 'victim'), 'original')
      File.symlink(File.join(victim_dir, 'victim'), File.join(root, '404.built'))

      expect { described_class.write('404.built', 'new') }.to raise_error(described_class::UnsafePath)
      expect(File.read(File.join(victim_dir, 'victim'))).to eq('original')
    ensure
      FileUtils.rm_rf(victim_dir)
    end

    it 'writes the sitemap.built and the two feed files, creating feed/ as needed' do
      described_class.write('sitemap.built', 'map')
      described_class.write('feed/rss.built', 'rss')
      described_class.write('feed/atom.built', 'atom')

      expect(File.read(File.join(root, 'sitemap.built'))).to eq('map')
      expect(File.read(File.join(root, 'feed/rss.built'))).to eq('rss')
      expect(File.read(File.join(root, 'feed/atom.built'))).to eq('atom')
      expect(Dir.children(root)).to contain_exactly('sitemap.built', 'feed')
      expect(Dir.children(File.join(root, 'feed'))).to contain_exactly('rss.built', 'atom.built')
    end

    it 'removes the feed directory with its last feed file, and leaves the root alone' do
      described_class.write('feed/rss.built', 'rss')
      described_class.delete('feed/rss.built')

      expect(Dir.exist?(File.join(root, 'feed'))).to be(false)
      expect(Dir.exist?(root)).to be(true)
    end

    it 'refuses any other name in the feed directory or at the root' do
      %w[feed/other feed/rss.xml feed/rss feed/atom sitemap feed/rss.built.tmp feed/rss/x feed/x/rss feed sitemap.xml sitemap/x sitemap.built/x feed/.htaccess feed/rss.tmp].each do |path|
        expect { described_class.write(path, 'x') }.to raise_error(described_class::UnsafePath), "expected write(#{path}) refused"
        expect { described_class.delete(path) }.to raise_error(described_class::UnsafePath), "expected delete(#{path}) refused"
      end
      expect(Dir.children(root)).to be_empty
    end

    it 'refuses a traversal path that resolves to the sitemap.built or a feed file' do
      %w[posts/../sitemap.built pages/x/../../sitemap.built ./sitemap.built posts/../feed/rss.built feed/../feed/atom.built ./feed/rss.built feed/./rss.built].each do |path|
        expect { described_class.write(path, 'x') }.to raise_error(described_class::UnsafePath), "expected write(#{path}) refused"
        expect { described_class.delete(path) }.to raise_error(described_class::UnsafePath), "expected delete(#{path}) refused"
      end
    end

    it 'refuses the sitemap.built and the feed files when they are symlinks, or when feed is a symlinked directory' do
      victim_dir = Dir.mktmpdir('v7cms_victim')
      File.write(File.join(victim_dir, 'victim'), 'original')
      File.symlink(File.join(victim_dir, 'victim'), File.join(root, 'sitemap.built'))
      File.symlink(victim_dir, File.join(root, 'feed'))

      expect { described_class.write('sitemap.built', 'new') }.to raise_error(described_class::UnsafePath)
      expect { described_class.delete('sitemap.built') }.to raise_error(described_class::UnsafePath)
      expect { described_class.write('feed/rss.built', 'new') }.to raise_error(described_class::UnsafePath)
      expect(File.read(File.join(victim_dir, 'victim'))).to eq('original')
      expect(Dir.children(victim_dir)).to eq(['victim'])
    ensure
      FileUtils.rm_rf(victim_dir)
    end

    it 'refuses a path that only looks like it is inside an owned directory' do
      expect { described_class.write('posts/../index.html', 'x') }.to raise_error(described_class::UnsafePath)
      expect { described_class.write('posts/../other.html', 'x') }.to raise_error(described_class::UnsafePath)
      expect { described_class.write('postscript/index.html', 'x') }.to raise_error(described_class::UnsafePath)
    end

    it 'refuses an absolute path' do
      expect { described_class.write('/etc/hosts', 'x') }
        .to raise_error(described_class::UnsafePath)
    end

    it 'refuses to write through a symlinked directory' do
      outside = Dir.mktmpdir('v7cms_outside')
      FileUtils.mkdir_p(File.join(root, 'posts'))
      File.symlink(outside, File.join(root, 'posts', 'linked'))

      expect { described_class.write('posts/linked/index.html', 'x') }
        .to raise_error(described_class::UnsafePath)
      expect(Dir.children(outside)).to be_empty
    ensure
      FileUtils.rm_rf(outside)
    end
  end

  describe '.delete' do
    it 'removes the file and its empty parent directories' do
      described_class.write('pages/a/b/index.html', 'x')
      described_class.write('pages/a/index.html', 'y')

      described_class.delete('pages/a/b/index.html')

      expect(Dir.exist?(File.join(root, 'pages/a/b'))).to be(false)
      expect(File.exist?(File.join(root, 'pages/a/index.html'))).to be(true)
    end

    it 'refuses a path that escapes the root and leaves the outside file alone' do
      outside = File.expand_path('../outside-keep.txt', root)
      File.write(outside, 'keep')

      expect { described_class.delete('../outside-keep.txt') }
        .to raise_error(described_class::UnsafePath)
      expect(File.exist?(outside)).to be(true)
    ensure
      FileUtils.rm_f(outside)
    end

    it 'refuses a path containing a NUL byte' do
      expect { described_class.delete("posts/a\0b/index.html") }
        .to raise_error(described_class::UnsafePath)
    end

    it 'keeps the top-level directory' do
      described_class.write('posts/x/index.html', 'x')

      described_class.delete('posts/x/index.html')

      expect(Dir.exist?(File.join(root, 'posts/x'))).to be(false)
      expect(Dir.exist?(File.join(root, 'posts'))).to be(true)
    end

    it 'deletes the root index.html and keeps the root directory' do
      described_class.write('index.html', 'home')

      described_class.delete('index.html')

      expect(File.exist?(File.join(root, 'index.html'))).to be(false)
      expect(Dir.exist?(root)).to be(true)
    end

    it 'is a no-op for a missing file' do
      expect(described_class.delete('posts/nope/index.html')).to be(true)
    end

    it 'raises when the file cannot be deleted, instead of reporting success' do
      described_class.write('posts/locked/index.html', 'x')
      target = File.join(File.expand_path(root), 'posts/locked/index.html')
      allow(File).to receive(:delete).and_call_original
      allow(File).to receive(:delete).with(target).and_raise(Errno::EACCES)

      expect { described_class.delete('posts/locked/index.html') }.to raise_error(Errno::EACCES)
      expect(File.exist?(target)).to be(true)
    end
  end
end

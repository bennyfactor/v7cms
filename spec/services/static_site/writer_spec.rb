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

    it 'is a no-op for a missing file' do
      expect(described_class.delete('posts/nope/index.html')).to be(true)
    end
  end
end

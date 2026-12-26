# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'fileutils'

RSpec.describe V7CMS::ImageVariants do
  let(:base) { Dir.mktmpdir('v7cms_variants') }
  let(:key) { '2025/01/photo.jpg' }

  before do
    allow(V7CMS::Asset).to receive(:storage_adapter).and_return(V7CMS::Storage::LocalAdapter.new(base_path: base))
  end

  after { FileUtils.rm_rf(base) }

  def make_image(storage_key, size)
    path = File.join(base, storage_key)
    FileUtils.mkdir_p(File.dirname(path))
    MiniMagick::Tool::Convert.new do |c|
      c.size size
      c << 'gradient:red-blue'
      c << path
    end
    path
  end

  def dims(size, storage_key)
    FastImage.size(File.join(base, described_class.key_for(size, storage_key)))
  end

  describe 'naming' do
    it 'builds keys and urls' do
      expect(described_class.key_for('w480', key)).to eq('_sized/w480/2025/01/photo.jpg')
      expect(described_class.url_for('w480', key)).to eq('/upload/_sized/w480/2025/01/photo.jpg')
    end

    it 'is eligible for jpeg, png and webp only' do
      expect(%w[image/jpeg image/png image/webp].map { |t| described_class.eligible?(t) }).to all(be true)
      expect(%w[image/gif image/svg+xml application/pdf].map { |t| described_class.eligible?(t) }).to all(be false)
    end
  end

  context 'with ImageMagick' do
    before { skip 'ImageMagick not available' unless described_class.available? }

    it 'makes all four copies for a large image, without upscaling' do
      make_image(key, '1600x900')
      made = described_class.generate(key, content_type: 'image/jpeg')

      expect(made).to contain_exactly('w480', 'w960', 'w1280', 'sq320')
      expect(dims('w480', key)).to eq([480, 270])
      expect(dims('w960', key)).to eq([960, 540])
      expect(dims('w1280', key)).to eq([1280, 720])
      expect(dims('sq320', key)).to eq([320, 320])
    end

    it 'skips widths the original is not strictly wider than' do
      make_image(key, '960x700')
      expect(described_class.generate(key, content_type: 'image/jpeg')).to contain_exactly('w480', 'sq320')
    end

    it 'does not make a width copy equal to the original width' do
      make_image(key, '480x480')
      expect(described_class.generate(key, content_type: 'image/jpeg')).to eq(['sq320'])
    end

    it 'skips the square unless both dimensions are at least 320' do
      make_image(key, '1000x300')
      expect(described_class.generate(key, content_type: 'image/jpeg')).to contain_exactly('w480', 'w960')
    end

    it 'makes nothing for a small image' do
      make_image(key, '300x300')
      expect(described_class.generate(key, content_type: 'image/jpeg')).to eq([])
    end

    it 'keeps format and file name' do
      png = '2025/01/shot.png'
      make_image(png, '1000x1000')
      described_class.generate(png, content_type: 'image/png')
      expect(FastImage.type(File.join(base, described_class.key_for('w480', png)))).to eq(:png)
      expect(FastImage.type(File.join(base, described_class.key_for('sq320', png)))).to eq(:png)
    end

    it 'ignores gif and svg' do
      make_image('2025/01/a.gif', '1600x900')
      expect(described_class.generate('2025/01/a.gif', content_type: 'image/gif')).to eq([])
      File.write(File.join(base, '2025/01/b.svg'), '<svg/>')
      expect(described_class.generate('2025/01/b.svg', content_type: 'image/svg+xml')).to eq([])
      expect(Dir.exist?(File.join(base, '_sized'))).to be(false)
    end

    it 'reads dimensions itself when not given' do
      make_image(key, '600x600')
      expect(described_class.generate(key, content_type: 'image/jpeg')).to contain_exactly('w480', 'sq320')
    end

    it 'is idempotent and remakes copies with force' do
      make_image(key, '1600x900')
      described_class.generate(key, content_type: 'image/jpeg')
      copy = File.join(base, described_class.key_for('w480', key))
      File.utime(Time.at(0), Time.at(0), copy)

      described_class.generate(key, content_type: 'image/jpeg')
      expect(File.mtime(copy)).to eq(Time.at(0))

      described_class.generate(key, content_type: 'image/jpeg', force: true)
      expect(File.mtime(copy)).to be > Time.at(0)
    end

    it 'leaves no temporary file behind' do
      make_image(key, '1600x900')
      described_class.generate(key, content_type: 'image/jpeg')
      files = Dir.glob(File.join(base, '_sized', '**', '*')).select { |f| File.file?(f) }
      expect(files.map { |f| File.basename(f) }.uniq).to eq(['photo.jpg'])
      expect(files.size).to eq(4)
    end

    it 'cleans up its temporary file when processing fails' do
      make_image(key, '1600x900')
      allow(File).to receive(:rename).and_raise(Errno::EACCES)
      expect { expect(described_class.generate(key, content_type: 'image/jpeg')).to eq([]) }.to output(/Permission/).to_stderr
      expect(Dir.glob(File.join(base, '_sized', '**', '*')).select { |f| File.file?(f) }).to be_empty
    end

    it 'returns [] and warns when processing raises' do
      make_image(key, '1600x900')
      allow(ImageProcessing::MiniMagick).to receive(:source).and_raise(StandardError, 'boom')
      expect { expect(described_class.generate(key, content_type: 'image/jpeg')).to eq([]) }
        .to output(/boom/).to_stderr
    end

    it 'refuses reserved and escaping keys' do
      make_image(key, '1600x900')
      expect(described_class.generate('_sized/w480/x.jpg', content_type: 'image/jpeg')).to eq([])
      expect(described_class.generate('../photo.jpg', content_type: 'image/jpeg')).to eq([])
    end

    it 'lists existing copies' do
      make_image(key, '600x600')
      described_class.generate(key, content_type: 'image/jpeg')
      expect(described_class.existing(key)).to eq(
        'w480' => '/upload/_sized/w480/2025/01/photo.jpg',
        'sq320' => '/upload/_sized/sq320/2025/01/photo.jpg'
      )
    end

    it 'deletes copies and prunes emptied directories' do
      make_image(key, '1600x900')
      make_image('2025/01/other.jpg', '1600x900')
      described_class.generate(key, content_type: 'image/jpeg')
      described_class.generate('2025/01/other.jpg', content_type: 'image/jpeg')

      described_class.delete(key)
      expect(described_class.existing(key)).to eq({})
      expect(described_class.existing('2025/01/other.jpg').size).to eq(4)

      described_class.delete('2025/01/other.jpg')
      expect(Dir.children(File.join(base, '_sized'))).to eq([])
      expect(File.file?(File.join(base, key))).to be(true)
    end
  end

  context 'without ImageMagick' do
    before { allow(described_class).to receive(:available?).and_return(false) }

    it 'generates nothing' do
      File.binwrite(File.join(base, 'a.jpg'), 'x')
      expect(described_class.generate('a.jpg', content_type: 'image/jpeg', width: 2000, height: 2000)).to eq([])
    end
  end

  describe '.backfill' do
    before { skip 'ImageMagick not available' unless described_class.available? }

    def asset_for(storage_key, content_type, width, height)
      V7CMS::Asset.create!(filename: File.basename(storage_key), original_filename: File.basename(storage_key),
                           content_type: content_type, file_size: 10, storage_key: storage_key,
                           width: width, height: height)
    end

    it 'makes missing copies, skips ineligible images, and removes the old cache' do
      make_image('2025/01/big.jpg', '1000x1000')
      make_image('2025/01/tiny.png', '100x100')
      asset_for('2025/01/big.jpg', 'image/jpeg', 1000, 1000)
      asset_for('2025/01/tiny.png', 'image/png', 100, 100)
      asset_for('2025/01/anim.gif', 'image/gif', 500, 500)
      FileUtils.mkdir_p(File.join(base, '.cache/w200'))

      counts = described_class.backfill
      expect(counts).to eq(looked_at: 3, made: 3, skipped: 1, failed: 0)
      expect(Dir.exist?(File.join(base, '.cache'))).to be(false)

      expect(described_class.backfill).to eq(looked_at: 3, made: 0, skipped: 1, failed: 0)
      expect(described_class.backfill(force: true)).to eq(looked_at: 3, made: 3, skipped: 1, failed: 0)
    end

    it 'counts a missing file as a failure' do
      asset_for('2025/01/gone.jpg', 'image/jpeg', 1000, 1000)
      expect(described_class.backfill).to eq(looked_at: 1, made: 0, skipped: 0, failed: 1)
    end
  end
end

# frozen_string_literal: true

require 'spec_helper'
require 'rake'
require 'tmpdir'

RSpec.describe 'v7cms:images:resize and v7cms:import_assets' do # rubocop:disable RSpec/DescribeClass
  let(:root) { Dir.mktmpdir('v7cms_task_root') }
  let(:base) { File.join(root, 'upload') }

  around do |example|
    original = Rake.application
    example.run
  ensure
    Rake.application = original
    FileUtils.rm_rf(root)
  end

  before do
    Rake.application = Rake::Application.new
    load File.join(V7CMS.gem_root, 'lib/v7cms/tasks/v7cms.rake')
    allow(V7CMS::Asset).to receive(:storage_adapter).and_return(V7CMS::Storage::LocalAdapter.new(base_path: base))
  end

  def make_image(key, size)
    path = File.join(base, key)
    FileUtils.mkdir_p(File.dirname(path))
    MiniMagick::Tool::Convert.new do |c|
      c.size size
      c << 'gradient:red-blue'
      c << path
    end
  end

  describe 'import_assets' do
    include OrientedImage

    it 'still imports files when the upload directory itself lives under a _sized or .cache path' do
      odd_root = File.join(root, '_sized', '.cache', 'site')
      odd_base = File.join(odd_root, 'upload')
      FileUtils.mkdir_p(File.join(odd_base, '2025/01'))
      File.binwrite(File.join(odd_base, '2025/01/real.jpg'), 'x')
      allow(V7CMS).to receive(:project_root).and_return(odd_root)

      expect { Rake::Task['v7cms:import_assets'].invoke }.to output(/Imported: 1/).to_stdout
      expect(V7CMS::Asset.pluck(:storage_key)).to eq(['2025/01/real.jpg'])
    end

    it 'stores displayed dimensions for an oriented photo' do
      skip 'ImageMagick not available' unless V7CMS::ImageVariants.available?
      write_oriented_jpeg(File.join(base, '2025/01/phone.jpg'), '1600x700')
      allow(V7CMS).to receive(:project_root).and_return(root)

      expect { Rake::Task['v7cms:import_assets'].invoke }.to output(/Imported: 1/).to_stdout
      expect(V7CMS::Asset.first.slice(:width, :height).values).to eq([700, 1600])
    end

    it 'skips _sized and .cache files' do
      allow(V7CMS).to receive(:project_root).and_return(root)
      dir = base
      FileUtils.mkdir_p([File.join(dir, '2025/01'), File.join(dir, '_sized/w480/2025/01'), File.join(dir, '.cache/w1')])
      File.binwrite(File.join(dir, '2025/01/real.jpg'), 'x')
      File.binwrite(File.join(dir, '_sized/w480/2025/01/real.jpg'), 'x')
      File.binwrite(File.join(dir, '.cache/w1/real.jpg'), 'x')

      expect { Rake::Task['v7cms:import_assets'].invoke }.to output(/Imported: 1/).to_stdout
      expect(V7CMS::Asset.pluck(:storage_key)).to eq(['2025/01/real.jpg'])
    end
  end

  describe 'images:resize' do
    it 'exits non-zero when ImageMagick is unavailable' do
      allow(V7CMS::ImageVariants).to receive(:available?).and_return(false)
      expect { Rake::Task['v7cms:images:resize'].invoke }
        .to raise_error(SystemExit) { |e| expect(e.status).not_to eq(0) }
        .and output(/ImageMagick/).to_stdout
    end

    it 'prints one summary line and rebuilds when copies were made' do
      skip 'ImageMagick not available' unless V7CMS::ImageVariants.available?
      make_image('2025/01/big.jpg', '1000x1000')
      V7CMS::Asset.create!(filename: 'big.jpg', original_filename: 'big.jpg', content_type: 'image/jpeg',
                           file_size: 10, storage_key: '2025/01/big.jpg', width: 1000, height: 1000)
      expect(V7CMS::StaticSite).to receive(:build_all).once.and_return(built: [], removed: [], failed: [])

      expect { Rake::Task['v7cms:images:resize'].invoke }
        .to output(/1 images looked at, 3 copies made, 0 skipped \(ineligible\), 0 failed/).to_stdout
    end

    it 'says pages already built keep their images when no copy was made' do
      skip 'ImageMagick not available' unless V7CMS::ImageVariants.available?
      expect { Rake::Task['v7cms:images:resize'].invoke }
        .to output(/already built keep their current images.*rake v7cms:build/m).to_stdout
    end

    it 'prints a progress line every 25 assets' do
      skip 'ImageMagick not available' unless V7CMS::ImageVariants.available?
      26.times do |i|
        V7CMS::Asset.create!(filename: "a#{i}.jpg", original_filename: "a#{i}.jpg", content_type: 'image/jpeg',
                             file_size: 10, storage_key: "2025/01/a#{i}.jpg", width: 900, height: 900)
      end

      expect { Rake::Task['v7cms:images:resize'].invoke }.to output(/^25 of 26 images$/).to_stdout
    end

    it 'sweeps old temporary files before it starts' do
      skip 'ImageMagick not available' unless V7CMS::ImageVariants.available?
      dir = File.join(base, '_sized/w480/2025/01')
      FileUtils.mkdir_p(dir)
      old = File.join(dir, '.aaa.tmp.jpg')
      fresh = File.join(dir, '.bbb.tmp.jpg')
      [old, fresh].each { |f| File.write(f, 'x') }
      File.utime(Time.now - 7200, Time.now - 7200, old)

      expect { Rake::Task['v7cms:images:resize'].invoke }.to output.to_stdout
      expect([File.exist?(old), File.exist?(fresh)]).to eq([false, true])
    end

    it 'does not rebuild when nothing was made' do
      skip 'ImageMagick not available' unless V7CMS::ImageVariants.available?
      expect(V7CMS::StaticSite).not_to receive(:build_all)
      expect { Rake::Task['v7cms:images:resize'].invoke }.to output(/0 images looked at, 0 copies made/).to_stdout
    end
  end
end

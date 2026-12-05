# frozen_string_literal: true

require 'spec_helper'
require 'fastimage'
require 'fileutils'
require 'tmpdir'

RSpec.describe V7CMS::ImageTransformer do
  describe '.available?' do
    it 'returns a boolean' do
      expect([true, false]).to include(described_class.available?)
    end

    it 'caches the result' do
      result1 = described_class.available?
      result2 = described_class.available?
      expect(result1).to eq(result2)
    end
  end

  describe '.parse_params' do
    it 'extracts width parameter' do
      params = described_class.parse_params('w' => '400')
      expect(params[:width]).to eq(400)
    end

    it 'extracts height parameter' do
      params = described_class.parse_params('h' => '300')
      expect(params[:height]).to eq(300)
    end

    it 'extracts fit parameter' do
      params = described_class.parse_params('fit' => 'crop')
      expect(params[:fit]).to eq('crop')
    end

    it 'extracts quality parameter' do
      params = described_class.parse_params('q' => '80')
      expect(params[:quality]).to eq(80)
    end

    it 'extracts format parameter' do
      params = described_class.parse_params('format' => 'webp')
      expect(params[:format]).to eq('webp')
    end

    it 'ignores invalid parameters' do
      params = described_class.parse_params('invalid' => 'value', 'w' => '400')
      expect(params.keys).to contain_exactly(:width)
    end

    it 'returns empty hash for empty params' do
      expect(described_class.parse_params({})).to eq({})
    end
  end

  describe '.cache_key' do
    it 'generates consistent cache key from params' do
      params = { width: 400, height: 300, fit: 'crop' }
      key = described_class.cache_key(params)
      expect(key).to eq('fit-crop_h300_w400')
    end

    it 'returns nil for empty params' do
      expect(described_class.cache_key({})).to be_nil
    end

    it 'sorts params for consistent ordering' do
      params1 = { height: 300, width: 400 }
      params2 = { width: 400, height: 300 }
      expect(described_class.cache_key(params1)).to eq(described_class.cache_key(params2))
    end
  end

  # Runs the real ImageMagick pipeline so an image_processing or mini_magick
  # upgrade that breaks resizing shows up here. CI installs ImageMagick; the
  # examples are skipped on machines without it.
  describe '.transform', if: described_class.available? do
    let(:tmpdir) { Dir.mktmpdir('v7cms-image-transformer') }
    let(:source) { File.join(tmpdir, 'source.png') }

    before do
      MiniMagick::Tool::Convert.new do |convert|
        convert.size '400x300'
        convert << 'xc:steelblue'
        convert << source
      end
    end

    after { FileUtils.remove_entry(tmpdir) }

    def transformed(params, name)
      dest = File.join(tmpdir, 'out', name)
      expect(described_class.transform(source, params, dest)).to be true
      dest
    end

    it 'crops to the exact size' do
      dest = transformed({ width: 100, height: 80, fit: 'crop' }, 'crop.png')
      expect(FastImage.size(dest)).to eq([100, 80])
    end

    it 'fits inside the box and keeps the aspect ratio' do
      dest = transformed({ width: 120, height: 120, fit: 'contain' }, 'contain.png')
      expect(FastImage.size(dest)).to eq([120, 90])
    end

    it 'limits the width without a fit and does not upscale' do
      expect(FastImage.size(transformed({ width: 50 }, 'limit.png'))).to eq([50, 38])
      expect(FastImage.size(transformed({ width: 800 }, 'large.png'))).to eq([400, 300])
    end

    it 'converts the format and applies quality' do
      dest = transformed({ width: 200, quality: 60, format: 'jpg' }, 'converted.jpg')
      expect(FastImage.type(dest)).to eq(:jpeg)
      expect(FastImage.size(dest)).to eq([200, 150])
    end

    it 'returns false for empty params' do
      expect(described_class.transform(source, {}, File.join(tmpdir, 'none.png'))).to be false
    end
  end
end

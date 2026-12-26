# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'fileutils'

RSpec.describe V7CMS::ImageVariants do
  include OrientedImage

  let(:base) { Dir.mktmpdir('v7cms_variants') }
  let(:key) { '2025/01/photo.jpg' }

  # Four 400px bands, as a lossless PNG so pixel colours can be asserted.
  let(:bands) { { red: [255, 0, 0], green: [0, 128, 0], blue: [0, 0, 255], yellow: [255, 255, 0] } }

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

  def make_oriented_image(storage_key, size)
    write_oriented_jpeg(File.join(base, storage_key), size)
  end

  # Red, green, blue, yellow bands, side by side (wide) or stacked (tall).
  def make_banded_image(storage_key, direction)
    path = File.join(base, storage_key)
    FileUtils.mkdir_p(File.dirname(path))
    MiniMagick::Tool::Convert.new do |c|
      c.size '400x400'
      bands.each_key { |name| c << "xc:#{name}" }
      c << (direction == :wide ? '+append' : '-append')
      c << path
    end
    path
  end

  # The colour name nearest the pixel at (x, y) of the 320px square copy (col, row).
  def square_colour(storage_key, col, row)
    pixels = MiniMagick::Image.open(File.join(base, described_class.key_for('sq320', storage_key))).get_pixels
    rgb = pixels[row][col]
    bands.min_by { |_, c| c.zip(rgb).sum { |a, b| (a - b)**2 } }.first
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

    describe 'EXIF orientation' do
      let(:oriented) { '2025/01/phone.jpg' }

      it 'returns displayed dimensions for a file stored with orientation 6' do
        path = make_oriented_image(oriented, '1600x900')
        expect(described_class.dimensions(path)).to eq([900, 1600])
        plain = make_image('2025/01/plain.jpg', '1600x900')
        expect(described_class.dimensions(plain)).to eq([1600, 900])
        expect(described_class.dimensions(File.join(base, 'missing.jpg'))).to be_nil
      end

      it 'decides copies from displayed dimensions' do
        make_oriented_image(oriented, '1600x700')
        # displayed 700x1600: only w480 and sq320 apply (the stored 1600 width would also give w960 and w1280)
        made = described_class.generate(oriented, content_type: 'image/jpeg')
        expect(made).to contain_exactly('w480', 'sq320')
        expect(dims('w480', oriented)).to eq([480, 1097])
      end

      it 'makes portrait copies' do
        make_oriented_image(oriented, '1600x900')
        described_class.generate(oriented, content_type: 'image/jpeg')
        copy = File.join(base, described_class.key_for('w480', oriented))
        width, height = FastImage.size(copy)
        expect(height).to be > width
        expect(FastImage.new(copy).orientation).to be_nil.or eq(1)
      end
    end

    it 'passes the quality setting to JPEG output but not to PNG output' do
      make_image(key, '1000x1000')
      make_image('2025/01/shot.png', '1000x1000')
      qualities = []
      # rubocop:disable RSpec/AnyInstance
      allow_any_instance_of(ImageProcessing::Builder).to receive(:saver).and_wrap_original do |original, *args, **opts|
        qualities << opts[:quality]
        original.call(*args, **opts)
      end
      # rubocop:enable RSpec/AnyInstance

      described_class.generate('2025/01/shot.png', content_type: 'image/png')
      expect(qualities).to be_empty
      described_class.generate(key, content_type: 'image/jpeg')
      expect(qualities.uniq).to eq([82])
    end

    it 'ignores gif and svg' do
      make_image('2025/01/a.gif', '1600x900')
      expect(described_class.generate('2025/01/a.gif', content_type: 'image/gif')).to eq([])
      File.write(File.join(base, '2025/01/b.svg'), '<svg/>')
      expect(described_class.generate('2025/01/b.svg', content_type: 'image/svg+xml')).to eq([])
      expect(Dir.exist?(File.join(base, '_sized'))).to be(false)
    end

    it 'does not accept unknown keyword arguments' do
      make_image(key, '600x600')
      expect { described_class.generate(key, content_type: 'image/jpeg', width: 600, height: 600) }
        .to raise_error(ArgumentError)
    end

    it 'keeps making the other sizes when one fails' do
      make_image(key, '1600x900')
      allow(described_class).to receive(:write_copy).and_wrap_original do |original, *args|
        raise 'disk full' if args[1].include?('/w960/')

        original.call(*args)
      end

      made = nil
      expect { made = described_class.generate(key, content_type: 'image/jpeg') }.to output(/disk full/).to_stderr
      expect(made).to contain_exactly('w480', 'w1280', 'sq320')
    end

    describe 'conversion options' do
      def commands_for
        commands = []
        # rubocop:disable RSpec/AnyInstance
        allow_any_instance_of(MiniMagick::Tool).to receive(:call).and_wrap_original do |original, *args, &block|
          commands << original.receiver.args.dup
          original.call(*args, &block)
        end
        # rubocop:enable RSpec/AnyInstance
        yield
        commands
      end

      it 'limits ImageMagick to one thread' do
        make_image(key, '1000x1000')
        commands = commands_for { described_class.generate(key, content_type: 'image/jpeg') }

        expect(commands).not_to be_empty
        commands.each { |args| expect(args.each_cons(3).to_a).to include(%w[-limit thread 1]) }
      end

      it 'keeps only the colour profile, not -strip, and reads with the matching decoder' do
        make_image(key, '1000x1000')
        commands = commands_for { described_class.generate(key, content_type: 'image/jpeg') }

        commands.each do |args|
          expect(args).not_to include('-strip')
          expect(args.each_cons(2).to_a).to include(['+profile', '!icc,*'])
          expect(args.grep(/\Ajpeg:/).size).to eq(1)
        end
      end

      it 'fails cleanly for a PNG file stored as a JPEG' do
        make_image('2025/01/lie.jpg', '1000x1000')
        png = File.join(base, '2025/01/lie.png')
        MiniMagick::Tool::Convert.new { |c| c << File.join(base, '2025/01/lie.jpg') << png }
        FileUtils.mv(png, File.join(base, '2025/01/lie.jpg'))

        result = nil
        expect { result = described_class.generate('2025/01/lie.jpg', content_type: 'image/jpeg') }.to output(/./).to_stderr
        expect(result).to eq([])
      end
    end

    describe 'comments and text properties' do
      def make_commented(storage_key, content_type_ext)
        path = File.join(base, storage_key)
        FileUtils.mkdir_p(File.dirname(path))
        MiniMagick::Tool::Convert.new do |c|
          c.size '1000x1000'
          c << 'gradient:red-blue'
          c.set 'comment', 'secret comment'
          c.set 'Author', 'secret author' if content_type_ext == 'png'
          c << path
        end
        path
      end

      def comment_of(path)
        MiniMagick::Tool::Identify.new do |i|
          i.format '%c'
          i << path
        end.strip
      end

      def raw_text(path)
        File.binread(path)
      end

      it 'removes a JPEG comment from every copy' do
        path = make_commented(key, 'jpg')
        expect(comment_of(path)).to eq('secret comment')

        described_class.generate(key, content_type: 'image/jpeg')

        %w[w480 sq320].each do |size|
          copy = File.join(base, described_class.key_for(size, key))
          expect(comment_of(copy)).to eq('')
          expect(raw_text(copy)).not_to include('secret comment')
        end
      end

      it 'removes PNG text chunks and the modification time from every copy' do
        path = make_commented('2025/01/photo.png', 'png')
        expect(raw_text(path)).to include('secret comment')

        described_class.generate('2025/01/photo.png', content_type: 'image/png')

        %w[w480 sq320].each do |size|
          copy = File.join(base, described_class.key_for(size, '2025/01/photo.png'))
          expect(comment_of(copy)).to eq('')
          bytes = raw_text(copy)
          expect(bytes).not_to include('secret comment')
          expect(bytes).not_to include('secret author')
          expect(bytes).not_to include('tEXt', 'zTXt', 'iTXt', 'tIME')
        end
      end
    end

    describe 'colour profiles' do
      let(:profile) do
        ['/System/Library/ColorSync/Profiles/Display P3.icc', '/usr/share/color/icc/colord/DisplayP3.icc',
         '/usr/share/color/icc/ghostscript/srgb.icc', '/usr/share/color/icc/colord/sRGB.icc',].find { |f| File.file?(f) }
      end

      it 'keeps the ICC profile and drops EXIF' do
        skip 'no ICC profile file on this machine' unless profile
        path = File.join(base, key)
        FileUtils.mkdir_p(File.dirname(path))
        MiniMagick::Tool::Convert.new do |c|
          c.size '1000x1000'
          c << 'gradient:red-blue'
          c.profile profile
          c << path
        end
        splice_exif(path, 1)
        expect(MiniMagick::Image.open(path).exif).not_to be_empty

        described_class.generate(key, content_type: 'image/jpeg')

        %w[w480 sq320].each do |size|
          copy = MiniMagick::Image.open(File.join(base, described_class.key_for(size, key)))
          expect(copy.data['profiles']).to include('icc')
          expect(copy.exif).to be_empty
        end
      end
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
      files = Dir.glob(File.join(base, '_sized', '**', '*'), File::FNM_DOTMATCH).select { |f| File.file?(f) && !f.include?('/.locks/') }
      expect(files.map { |f| File.basename(f) }.uniq).to eq(['photo.jpg'])
      expect(files.size).to eq(4)
    end

    it 'creates each destination only by renaming a finished temporary file' do
      make_image(key, '1600x900')
      dest = File.join(base, described_class.key_for('w480', key))
      renames = []
      allow(File).to receive(:rename).and_wrap_original do |original, from, to|
        renames << [from, to, File.exist?(to)]
        expect(File.size(from)).to be > 0
        original.call(from, to)
      end

      described_class.generate(key, content_type: 'image/jpeg')

      expect(renames.map { |_, to, _| to }).to include(dest)
      renames.each do |from, to, existed|
        expect(existed).to be(false)
        expect(File.basename(from)).to start_with('.')
        expect(File.dirname(from)).to eq(File.dirname(to))
      end
    end

    it 'never leaves the destination in a partial state when the write fails midway' do
      make_image(key, '1600x900')
      dest = File.join(base, described_class.key_for('w480', key))
      # rubocop:disable RSpec/AnyInstance
      allow_any_instance_of(ImageProcessing::Builder).to receive(:call) do |_builder, **opts|
        File.binwrite(opts[:destination], 'partial')
        expect(File.exist?(dest)).to be(false)
        raise 'disk full'
      end
      # rubocop:enable RSpec/AnyInstance
      expect { described_class.generate(key, content_type: 'image/jpeg') }.to output(/disk full/).to_stderr
      expect(File.exist?(dest)).to be(false)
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
      expect(Dir.children(File.join(base, '_sized'))).to eq(['.locks'])
      expect(File.file?(File.join(base, key))).to be(true)
    end
  end

  describe 'square crop around a focal point' do
    before { skip 'ImageMagick not available' unless described_class.available? }

    let(:wide) { 'bands/wide.png' }
    let(:tall) { 'bands/tall.png' }

    def crop(storage_key, focal)
      described_class.generate(storage_key, content_type: 'image/png', force: true, focal: focal)
    end

    # wide is 1600x400: scaled so the short side is 320 it is 1280x320, and the
    # square window slides along x. A band is 320 wide once scaled, so a window
    # centred on a band centre shows exactly that band.
    it 'centres the window on a focal point at the left, middle and right of a wide image' do
      make_banded_image(wide, :wide)

      crop(wide, [0.375, 0.5])
      expect([square_colour(wide, 10, 160), square_colour(wide, 310, 160)]).to eq([:green, :green])

      crop(wide, [0.625, 0.9])
      expect([square_colour(wide, 10, 160), square_colour(wide, 310, 160)]).to eq([:blue, :blue])
    end

    it 'clamps the window so it stays inside the image at the edges' do
      make_banded_image(wide, :wide)

      crop(wide, [0.0, 0.5])
      expect([square_colour(wide, 0, 0), square_colour(wide, 319, 319)]).to eq([:red, :red])

      crop(wide, [1.0, 0.5])
      expect([square_colour(wide, 0, 0), square_colour(wide, 319, 319)]).to eq([:yellow, :yellow])

      # 0.1 would put the window's left edge outside the image; it is held at 0
      crop(wide, [0.1, 0.5])
      expect([square_colour(wide, 0, 160), square_colour(wide, 319, 160)]).to eq([:red, :red])
    end

    it 'follows the vertical focal coordinate on a tall image' do
      make_banded_image(tall, :tall)

      crop(tall, [0.5, 0.125])
      expect([square_colour(tall, 160, 10), square_colour(tall, 160, 310)]).to eq([:red, :red])

      crop(tall, [0.1, 0.625])
      expect([square_colour(tall, 160, 10), square_colour(tall, 160, 310)]).to eq([:blue, :blue])

      crop(tall, [0.5, 1.0])
      expect([square_colour(tall, 160, 10), square_colour(tall, 160, 310)]).to eq([:yellow, :yellow])
    end

    it 'puts a mid-band focal point half and half' do
      make_banded_image(wide, :wide)
      crop(wide, [0.5, 0.5])
      expect([square_colour(wide, 10, 160), square_colour(wide, 310, 160)]).to eq([:green, :blue])
    end

    it 'with no focal point crops from the centre, as before' do
      make_banded_image(wide, :wide)
      described_class.generate(wide, content_type: 'image/png', force: true)
      expect([square_colour(wide, 10, 160), square_colour(wide, 310, 160)]).to eq([:green, :blue])
      expect(dims('sq320', wide)).to eq([320, 320])
    end

    it 'makes the square exactly 320 x 320 for awkward sizes and focal points' do
      fractions = [0.0, 0.5, 1.0]
      %w[1601x901 999x333 333x999 321x320 320x4000 4001x321 320x321 641x640].each do |size|
        name = "odd/#{size}.jpg"
        make_image(name, size)
        fractions.each do |fraction|
          described_class.generate(name, content_type: 'image/jpeg', force: true, focal: [fraction, fraction])
          expect(dims('sq320', name)).to eq([320, 320]), "#{size} focal #{fraction}: #{dims('sq320', name).inspect}"
          described_class.remake_square(name, content_type: 'image/jpeg', focal: [fraction, 1 - fraction])
          expect(dims('sq320', name)).to eq([320, 320]), "#{size} focal #{fraction}/#{1 - fraction}"
        end
      end
    end

    # Stored landscape (1600x400) with EXIF orientation 6, so it is shown as a
    # portrait 400x1600 turned a quarter clockwise: the stored left edge becomes
    # the displayed top. Displayed top to bottom: red, green, blue, yellow.
    it 'takes a focal point in displayed coordinates for a rotated photo' do
      rotated = 'bands/rotated.jpg'
      path = File.join(base, rotated)
      FileUtils.mkdir_p(File.dirname(path))
      MiniMagick::Tool::Convert.new do |c|
        c.size '400x400'
        bands.each_key { |name| c << "xc:#{name}" }
        c << '+append'
        c << path
      end
      splice_exif(path, 6)
      expect(described_class.dimensions(path)).to eq([400, 1600])

      { 0.125 => :red, 0.375 => :green, 0.625 => :blue, 0.875 => :yellow }.each do |y, colour|
        described_class.generate(rotated, content_type: 'image/jpeg', force: true, focal: [0.5, y])
        expect([square_colour(rotated, 160, 10), square_colour(rotated, 160, 310)]).to eq([colour, colour])
      end
      expect(dims('sq320', rotated)).to eq([320, 320])
    end

    it 'leaves the width copies alone' do
      make_banded_image(wide, :wide)
      crop(wide, [0.1, 0.5])
      expect(dims('w480', wide)).to eq([480, 120])
      expect(dims('sq320', wide)).to eq([320, 320])
    end

    it 'remakes only the requested copy' do
      make_banded_image(wide, :wide)
      described_class.generate(wide, content_type: 'image/png')
      w480 = File.join(base, described_class.key_for('w480', wide))
      File.write(w480, 'sentinel')

      described_class.remake_square(wide, content_type: 'image/png', focal: [0.0, 0.5])

      expect(File.read(w480)).to eq('sentinel')
      expect(square_colour(wide, 0, 0)).to eq(:red)
    end

    it 'keeps the old copy and leaves no temp file when a remake fails' do
      make_banded_image(wide, :wide)
      described_class.generate(wide, content_type: 'image/png')
      sq = File.join(base, described_class.key_for('sq320', wide))
      before = File.binread(sq)
      allow(ImageProcessing::MiniMagick).to receive(:source).and_raise(StandardError, 'boom')

      result = nil
      expect { result = crop(wide, [0.0, 0.5]) }.to output(/boom/).to_stderr
      expect(result).to include('sq320')
      expect(File.binread(sq)).to eq(before)
      expect(Dir.glob(File.join(base, '_sized/**/.*.tmp*'))).to eq([])
    end
  end

  describe 'remaking the square' do
    before { skip 'ImageMagick not available' unless described_class.available? }

    let(:wide) { 'bands/wide.png' }
    let(:square) { File.join(base, described_class.key_for('sq320', wide)) }

    def asset_for(storage_key, **attrs)
      V7CMS::Asset.create!({ filename: File.basename(storage_key), original_filename: File.basename(storage_key),
                             content_type: 'image/png', file_size: 10, storage_key: storage_key,
                             width: 1600, height: 400 }.merge(attrs))
    end

    it 'removes the old square when the remake fails, and a later remake makes the right crop' do
      make_banded_image(wide, :wide)
      described_class.generate(wide, content_type: 'image/png')
      expect(File.file?(square)).to be(true)
      allow(ImageProcessing::MiniMagick).to receive(:source).and_raise(StandardError, 'boom')

      expect { described_class.remake_square(wide, content_type: 'image/png', focal: [0.0, 0.5]) }.to output(/boom/).to_stderr
      expect(File.exist?(square)).to be(false)
      expect(File.file?(File.join(base, described_class.key_for('w480', wide)))).to be(true)

      allow(ImageProcessing::MiniMagick).to receive(:source).and_call_original
      described_class.remake_square(wide, content_type: 'image/png', focal: [0.0, 0.5])
      expect(square_colour(wide, 0, 0)).to eq(:red)
    end

    it 'removes the old square when the image no longer qualifies for one' do
      make_image(wide, '1600x200')
      FileUtils.mkdir_p(File.dirname(square))
      File.write(square, 'old')

      described_class.remake_square(wide, content_type: 'image/png', focal: [0.5, 0.5])
      expect(File.exist?(square)).to be(false)
    end

    it 'crops for the focal point stored when the lock is held, not the one it was asked with' do
      make_banded_image(wide, :wide)
      asset = asset_for(wide, focal_x: 1.0, focal_y: 0.5)
      described_class.generate(wide, content_type: 'image/png', focal: asset.focal)
      allow(described_class).to receive(:with_key_lock).and_wrap_original do |original, *args, &block|
        asset.update_columns(focal_x: 0.0, focal_y: 0.5) # another request saved a later point
        original.call(*args, &block)
      end

      described_class.remake_square(wide, content_type: 'image/png', focal: [1.0, 0.5])
      expect(square_colour(wide, 0, 0)).to eq(:red)
    end

    it 'holds an exclusive lock on a lock file under _sized/.locks while it works' do
      make_banded_image(wide, :wide)
      attempt = nil
      allow(described_class).to receive(:write_copy).and_wrap_original do |original, *args|
        File.open(described_class.lock_path(wide), File::RDWR | File::CREAT) { |f| attempt = f.flock(File::LOCK_EX | File::LOCK_NB) }
        original.call(*args)
      end

      described_class.remake_square(wide, content_type: 'image/png', focal: [0.5, 0.5])
      expect(attempt).to be(false)
      expect(described_class.lock_path(wide)).to start_with(File.join(base, '_sized/.locks/'))
      File.open(described_class.lock_path(wide), File::RDWR | File::CREAT) do |f|
        expect(f.flock(File::LOCK_EX | File::LOCK_NB)).to eq(0)
      end
    end

    it 'keeps the lock file when the copies are deleted, and the sweep leaves lock files alone' do
      make_banded_image(wide, :wide)
      described_class.remake_square(wide, content_type: 'image/png', focal: [0.5, 0.5])
      lock = described_class.lock_path(wide)
      inode = File.stat(lock).ino
      File.utime(Time.now - 7200, Time.now - 7200, lock)

      expect(described_class.sweep_temp_files).to eq(0)
      expect(File.file?(lock)).to be(true)

      described_class.delete(wide)
      expect(File.stat(lock).ino).to eq(inode)
      expect(Dir.children(File.join(base, '_sized'))).to eq(['.locks'])
    end

    it 'lets generate, remake_square and delete for one key run one after another in one process' do
      make_banded_image(wide, :wide)
      described_class.generate(wide, content_type: 'image/png')
      described_class.remake_square(wide, content_type: 'image/png', focal: [0.0, 0.5])
      described_class.delete(wide) { FileUtils.rm_f(File.join(base, wide)) }
      expect(described_class.existing(wide)).to eq({})
      expect(File.exist?(File.join(base, wide))).to be(false)
    end

    it 'does not deadlock when a locked block takes the same key again' do
      make_banded_image(wide, :wide)
      described_class.delete(wide) do
        expect(described_class.generate(wide, content_type: 'image/png')).to include('sq320')
      end
      expect(described_class.existing(wide)).to eq({})
    end

    it 'takes the lock for generate, and for delete' do
      make_banded_image(wide, :wide)
      expect(described_class).to receive(:with_key_lock).with(wide).twice.and_call_original

      described_class.generate(wide, content_type: 'image/png')
      described_class.delete(wide)
    end

    it 'locks out a second process\'s writer for as long as delete holds the key, even after an earlier delete' do
      make_banded_image(wide, :wide)
      described_class.delete(wide)
      attempt = nil
      described_class.delete(wide) do
        File.open(described_class.lock_path(wide), File::RDWR | File::CREAT) { |f| attempt = f.flock(File::LOCK_EX | File::LOCK_NB) }
      end
      expect(attempt).to be(false)
    end

    it 'writes nothing and clears the copies when the original is removed just before the copy is published' do
      make_banded_image(wide, :wide)
      described_class.generate(wide, content_type: 'image/png')
      source = File.join(base, wide)
      # rubocop:disable RSpec/AnyInstance
      allow_any_instance_of(ImageProcessing::Pipeline).to receive(:call).and_wrap_original do |original, *args|
        original.call(*args).tap { FileUtils.rm_f(source) } # the conversion finished, then the delete ran
      end
      # rubocop:enable RSpec/AnyInstance

      described_class.remake_square(wide, content_type: 'image/png', focal: [0.0, 0.5])
      expect(described_class.existing(wide)).to eq({})
      expect(Dir.glob(File.join(base, '_sized/**/.*.tmp*'))).to eq([])
    end

    it 'clears the copies when the original is removed and the conversion then fails' do
      make_banded_image(wide, :wide)
      described_class.generate(wide, content_type: 'image/png')
      allow(described_class).to receive(:write_copy).and_wrap_original do |original, source, *rest|
        FileUtils.rm_f(source)
        original.call(source, *rest)
      end

      expect { described_class.remake_square(wide, content_type: 'image/png', focal: [0.0, 0.5]) }.not_to output(/./).to_stderr
      expect(described_class.existing(wide)).to eq({})
    end

    it 'makes no copies at all when a generate finds its original gone' do
      make_banded_image(wide, :wide)
      described_class.generate(wide, content_type: 'image/png')
      FileUtils.rm_f(File.join(base, wide))

      expect(described_class.generate(wide, content_type: 'image/png', force: true)).to eq([])
      expect(described_class.existing(wide)).to eq({})
    end

    it 'crops an upload\'s square for a focal point stored while it was converting' do
      make_banded_image(wide, :wide)
      asset = asset_for(wide, focal_x: 1.0, focal_y: 0.5)
      allow(described_class).to receive(:write_copy).and_wrap_original do |original, *args|
        asset.update_columns(focal_x: 0.0, focal_y: 0.5) if args[2] == 'w1280' # saved while the width copies are made
        original.call(*args)
      end

      described_class.generate(wide, content_type: 'image/png', focal: [1.0, 0.5])
      expect(square_colour(wide, 0, 0)).to eq(:red)
    end

    it 'uses the argument only when there is no asset row' do
      make_banded_image(wide, :wide)
      described_class.generate(wide, content_type: 'image/png', focal: [1.0, 0.5])
      expect(square_colour(wide, 0, 0)).to eq(:yellow)
    end

    it 'takes the same lock for each asset in a forced backfill' do
      make_banded_image(wide, :wide)
      asset_for(wide)
      expect(described_class).to receive(:with_key_lock).with(wide).and_call_original

      described_class.backfill(force: true)
    end

    it 'crops a forced backfill for the focal point stored when the lock is held' do
      make_banded_image(wide, :wide)
      asset = asset_for(wide, focal_x: 1.0, focal_y: 0.5)
      allow(described_class).to receive(:with_key_lock).and_wrap_original do |original, *args, &block|
        V7CMS::Asset.where(id: asset.id).update_all(focal_x: 0.0)
        original.call(*args, &block)
      end

      described_class.backfill(force: true)
      expect(square_colour(wide, 0, 0)).to eq(:red)
    end
  end

  describe 'reporting a forced backfill' do
    before { skip 'ImageMagick not available' unless described_class.available? }

    it 'counts nothing made and one failure when every rewrite fails, and keeps the old files' do
      make_image(key, '1000x1000')
      V7CMS::Asset.create!(filename: 'photo.jpg', original_filename: 'photo.jpg', content_type: 'image/jpeg',
                           file_size: 10, storage_key: key, width: 1000, height: 1000)
      described_class.generate(key, content_type: 'image/jpeg')
      present = described_class.existing(key).keys
      before = present.to_h { |size| [size, File.binread(File.join(base, described_class.key_for(size, key)))] }
      allow(described_class).to receive(:write_copy).and_raise(StandardError, 'boom')

      counts = nil
      expect { counts = described_class.backfill(force: true) }.to output(/boom/).to_stderr
      expect(counts).to eq(looked_at: 1, made: 0, skipped: 0, failed: 1)
      expect(described_class.existing(key).keys).to match_array(present)
      expect(before.all? { |size, bytes| File.binread(File.join(base, described_class.key_for(size, key))) == bytes }).to be(true)
    end

    it 'still returns the sizes present on disk from generate when forced writes fail' do
      make_image(key, '1000x1000')
      described_class.generate(key, content_type: 'image/jpeg')
      allow(described_class).to receive(:write_copy).and_raise(StandardError, 'boom')

      result = nil
      expect { result = described_class.generate(key, content_type: 'image/jpeg', force: true) }.to output(/boom/).to_stderr
      expect(result).to match_array(%w[w480 w960 sq320])
    end
  end

  context 'without ImageMagick' do
    before { allow(described_class).to receive(:available?).and_return(false) }

    it 'generates nothing' do
      File.binwrite(File.join(base, 'a.jpg'), 'x')
      expect(described_class.generate('a.jpg', content_type: 'image/jpeg')).to eq([])
    end

    it 'removes a square left from before when asked to remake it' do
      File.binwrite(File.join(base, 'a.jpg'), 'x')
      old = File.join(base, '_sized/sq320/a.jpg')
      FileUtils.mkdir_p(File.dirname(old))
      File.binwrite(old, 'old crop')

      expect(described_class.remake_square('a.jpg', content_type: 'image/jpeg')).to eq([])
      expect(File.exist?(old)).to be(false)
    end

    [Errno::ENOTEMPTY, Errno::ENOENT].each do |error|
      it "finishes a delete when pruning a shared directory raises #{error}" do
        copy = File.join(base, '_sized/w480', key)
        FileUtils.mkdir_p(File.dirname(copy))
        File.binwrite(copy, 'x')
        allow(Dir).to receive(:rmdir).and_raise(error)

        expect { described_class.delete(key) }.not_to raise_error
        expect(File.exist?(copy)).to be(false)
      end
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

    it 'passes each asset\'s focal point to the copy maker' do
      make_image('2025/01/big.jpg', '1000x1000')
      asset = asset_for('2025/01/big.jpg', 'image/jpeg', 1000, 1000)
      asset.update!(focal_x: 0.2, focal_y: 0.7)
      expect(described_class).to receive(:make_copies)
        .with('2025/01/big.jpg', 'image/jpeg', force: false, focal: [0.2, 0.7], only: nil).and_call_original

      described_class.backfill
    end

    it 'corrects stale stored dimensions to the displayed ones' do
      make_oriented_image('2025/01/phone.jpg', '1600x700')
      asset = asset_for('2025/01/phone.jpg', 'image/jpeg', 1600, 700)

      counts = described_class.backfill
      expect(counts).to eq(looked_at: 1, made: 2, skipped: 0, failed: 0)
      expect(asset.reload.slice(:width, :height).values).to eq([700, 1600])
    end

    it 'counts copies made for an asset that also had a failure' do
      make_image('2025/01/big.jpg', '1000x1000')
      asset_for('2025/01/big.jpg', 'image/jpeg', 1000, 1000)
      allow(described_class).to receive(:write_copy).and_wrap_original do |original, *args|
        raise 'boom' if args[1].include?('/w960/')

        original.call(*args)
      end

      counts = nil
      expect { counts = described_class.backfill }.to output(/boom/).to_stderr
      expect(counts).to eq(looked_at: 1, made: 2, skipped: 0, failed: 1)
    end

    it 'yields progress after each asset' do
      asset_for('2025/01/a.jpg', 'image/jpeg', 1000, 1000)
      asset_for('2025/01/b.jpg', 'image/jpeg', 1000, 1000)
      seen = []
      described_class.backfill { |done, total| seen << [done, total] }
      expect(seen).to eq([[1, 2], [2, 2]])
    end

    it 'counts a missing file as a failure' do
      asset_for('2025/01/gone.jpg', 'image/jpeg', 1000, 1000)
      expect(described_class.backfill).to eq(looked_at: 1, made: 0, skipped: 0, failed: 1)
    end
  end

  describe '.sweep_temp_files' do
    it 'removes old temporary files and keeps fresh ones and real copies' do
      dir = File.join(base, '_sized/w480/2025/01')
      FileUtils.mkdir_p(dir)
      old = File.join(dir, '.abc123.tmp.jpg')
      fresh = File.join(dir, '.def456.tmp.jpg')
      real = File.join(dir, 'photo.jpg')
      dotted = File.join(dir, '.keep')
      [old, fresh, real, dotted].each { |f| File.write(f, 'x') }
      File.utime(Time.now - 7200, Time.now - 7200, old)
      File.utime(Time.now - 7200, Time.now - 7200, real)
      File.utime(Time.now - 7200, Time.now - 7200, dotted)

      expect(described_class.sweep_temp_files).to eq(1)
      expect([old, fresh, real, dotted].map { |f| File.exist?(f) }).to eq([false, true, true, true])
    end

    it 'does nothing when there is no _sized directory' do
      expect(described_class.sweep_temp_files).to eq(0)
    end
  end
end

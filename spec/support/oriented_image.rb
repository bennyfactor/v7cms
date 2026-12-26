# frozen_string_literal: true

# Writes JPEGs that carry an EXIF orientation tag, like phone photos stored
# landscape but displayed portrait. ImageMagick will not write the tag itself,
# so a minimal big-endian EXIF APP1 segment is spliced in after the JPEG SOI.
module OrientedImage
  def write_oriented_jpeg(path, size, orientation: 6)
    FileUtils.mkdir_p(File.dirname(path))
    MiniMagick::Tool::Convert.new do |c|
      c.size size
      c << 'gradient:red-blue'
      c << path
    end
    splice_exif(path, orientation)
    raise "orientation tag not read back from #{path}" unless FastImage.new(path).orientation == orientation

    path
  end

  private

  def splice_exif(path, orientation)
    tiff = ['MM'.b, [42, 8, 1, 0x0112, 3, 1, orientation, 0, 0].pack('nNnnnNnnN')].join
    segment = "\xFF\xE1".b + [tiff.bytesize + 8].pack('n') + "Exif\0\0".b + tiff
    data = File.binread(path)
    File.binwrite(path, data.byteslice(0, 2) + segment + data.byteslice(2..))
  end
end

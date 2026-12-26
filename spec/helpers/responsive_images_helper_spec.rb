# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'fileutils'

RSpec.describe V7CMS::ResponsiveImagesHelper do
  let(:host) { Class.new { include V7CMS::ResponsiveImagesHelper }.new }
  let(:base) { Dir.mktmpdir('v7cms_responsive') }
  let(:key) { '2025/01/photo.jpg' }
  let(:sizes_attr) { '(max-width: 896px) 100vw, 896px' }

  before do
    allow(V7CMS::Asset).to receive(:storage_adapter).and_return(V7CMS::Storage::LocalAdapter.new(base_path: base))
  end

  after { FileUtils.rm_rf(base) }

  def touch_copy(size, storage_key = key)
    path = File.join(base, V7CMS::ImageVariants.key_for(size, storage_key))
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, 'x')
  end

  def create_asset(storage_key = key, width: 1600)
    V7CMS::Asset.create!(filename: File.basename(storage_key), original_filename: File.basename(storage_key),
                         content_type: 'image/jpeg', file_size: 10, storage_key: storage_key,
                         width: width, height: 900)
  end

  def img(html)
    Nokogiri::HTML.fragment(html).at('img')
  end

  describe '#responsive_content' do
    it 'adds srcset, sizes and lazy loading, keeping src' do
      create_asset(width: 1600)
      %w[w480 w960 w1280 sq320].each { |s| touch_copy(s) }
      tag = img(host.responsive_content(%(<p><img src="/upload/#{key}" alt="A"></p>)))

      expect(tag['src']).to eq("/upload/#{key}")
      expect(tag['srcset']).to eq(%w[w480 w960 w1280].map { |s| "/upload/_sized/#{s}/#{key} #{s[1..]}w" }.join(', '))
      expect(tag['sizes']).to eq(sizes_attr)
      expect([tag['loading'], tag['decoding'], tag['alt']]).to eq(%w[lazy async A])
    end

    it 'never puts the square copy in the srcset' do
      create_asset(width: 600)
      touch_copy('sq320')
      touch_copy('w480')

      expect(img(host.responsive_content(%(<img src="/upload/#{key}">)))['srcset']).not_to include('sq320')
    end

    it 'lists the original last, with its width, when it is at most 1280 wide' do
      create_asset(width: 1000)
      touch_copy('w480')
      touch_copy('w960')

      expect(img(host.responsive_content(%(<img src="/upload/#{key}">)))['srcset'])
        .to eq("/upload/_sized/w480/#{key} 480w, /upload/_sized/w960/#{key} 960w, /upload/#{key} 1000w")
    end

    it 'does not list an original wider than 1280' do
      create_asset(width: 2000)
      touch_copy('w1280')

      expect(img(host.responsive_content(%(<img src="/upload/#{key}">)))['srcset']).to eq("/upload/_sized/w1280/#{key} 1280w")
    end

    it 'lists only the copies when there is no asset record' do
      touch_copy('w480')

      expect(img(host.responsive_content(%(<img src="/upload/#{key}">)))['srcset']).to eq("/upload/_sized/w480/#{key} 480w")
    end

    it 'keeps loading and decoding that are already set' do
      create_asset
      touch_copy('w480')
      tag = img(host.responsive_content(%(<img src="/upload/#{key}" loading="eager" decoding="sync">)))

      expect([tag['loading'], tag['decoding']]).to eq(%w[eager sync])
    end

    it 'finds files for percent-encoded keys and encodes the srcset urls' do
      spaced = '2025/01/my photo.jpg'
      create_asset(spaced)
      touch_copy('w480', spaced)
      tag = img(host.responsive_content('<img src="/upload/2025/01/my%20photo.jpg">'))

      expect(tag['srcset']).to eq('/upload/_sized/w480/2025/01/my%20photo.jpg 480w')
    end

    it 'finds files for keys written with a literal space' do
      spaced = '2025/01/my photo.jpg'
      touch_copy('w480', spaced)
      tag = img(host.responsive_content('<img src="/upload/2025/01/my photo.jpg">'))

      expect(tag['srcset']).to eq('/upload/_sized/w480/2025/01/my%20photo.jpg 480w')
    end

    it 'leaves an image with no width copy untouched, byte for byte' do
      touch_copy('sq320')
      html = %(<p>caf\u00e9 &amp; <img   src="/upload/#{key}" alt="x"></p>)

      expect(host.responsive_content(html)).to equal(html)
    end

    it 'leaves other sources alone' do
      %w[w480].each { |s| touch_copy(s) }
      touch_copy('w480', "#{key}?x")
      html = [%(<img src="/upload/#{key}?w=200">), %(<img src="https://example.com/upload/#{key}">),
              %(<img src="/upload/_sized/w480/#{key}">), %(<img src="/upload/#{key}" srcset="a 1x">),
              %(<img alt="no src">),].join

      expect(host.responsive_content(html)).to equal(html)
    end

    it 'returns nil and empty content as given' do
      expect(host.responsive_content(nil)).to be_nil
      expect(host.responsive_content('')).to eq('')
    end

    it 'looks the assets up in one query' do
      keys = %w[2025/01/a.jpg 2025/01/b.jpg 2025/01/c.jpg]
      keys.each { |k| create_asset(k) && touch_copy('w480', k) }
      html = keys.map { |k| %(<img src="/upload/#{k}">) }.join

      queries = []
      sub = ActiveSupport::Notifications.subscribe('sql.active_record') { |*, p| queries << p[:sql] if p[:sql].match?(/assets/i) }
      host.responsive_content(html)
      ActiveSupport::Notifications.unsubscribe(sub)

      expect(queries.size).to eq(1)
    end

    # rubocop:disable RSpec/MultipleExpectations
    it 'does not damage typical editor markup' do
      create_asset
      touch_copy('w480')
      html = <<~HTML.chomp
        <h2>Caf\u00e9 \u2014 na\u00efve &amp; \u00fc &lt;b&gt; &copy;</h2><p>Hi <strong>there</strong>, <a href="/posts/x?a=1&amp;b=2" target="_blank" rel="noopener noreferrer">link</a><br>line</p><ol><li>one</li><li class="ql-indent-1">two</li></ol><iframe class="ql-video" frameborder="0" allowfullscreen="true" src="https://www.youtube.com/embed/abc"></iframe><p><img src="/upload/#{key}"></p>
      HTML
      out = Nokogiri::HTML.fragment(host.responsive_content(html))

      expect(out.at('h2').text).to eq("Caf\u00e9 \u2014 na\u00efve & \u00fc <b> \u00a9")
      expect(out.at('a')['href']).to eq('/posts/x?a=1&b=2')
      expect(out.at('a')['target']).to eq('_blank')
      expect(out.css('li').map(&:text)).to eq(%w[one two])
      expect(out.at('li.ql-indent-1')).not_to be_nil
      expect(out.at('iframe.ql-video')['src']).to eq('https://www.youtube.com/embed/abc')
      expect(out.at('iframe')['allowfullscreen']).to eq('true')
      expect(out.at('br')).not_to be_nil
    end
    # rubocop:enable RSpec/MultipleExpectations
  end

  describe '#responsive_srcset' do
    it 'gives srcset and sizes for an upload url' do
      create_asset
      touch_copy('w480')

      expect(host.responsive_srcset("/upload/#{key}")).to eq(srcset: "/upload/_sized/w480/#{key} 480w", sizes: sizes_attr)
    end

    it 'treats an absolute url on this site as a local upload' do
      create_asset
      touch_copy('w480')

      expect(host.responsive_srcset("https://example.com/upload/#{key}", site_url: 'https://example.com/'))
        .to eq(srcset: "/upload/_sized/w480/#{key} 480w", sizes: sizes_attr)
      expect(host.responsive_srcset("https://other.test/upload/#{key}", site_url: 'https://example.com')).to be_nil
    end

    it 'gives nil when there are no width copies or the url is not a plain upload' do
      expect(host.responsive_srcset("/upload/#{key}")).to be_nil
      expect(host.responsive_srcset('https://example.com/a.jpg')).to be_nil
      expect(host.responsive_srcset(nil)).to be_nil
    end
  end
end

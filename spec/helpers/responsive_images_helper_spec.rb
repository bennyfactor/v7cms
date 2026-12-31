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

  def touch_widths(storage_key = key)
    %w[w480 w960 w1280].each { |size| touch_copy(size, storage_key) }
  end

  def widths_srcset(storage_key = key)
    %w[w480 w960 w1280].map { |size| "/upload/_sized/#{size}/#{encode(storage_key)} #{size[1..]}w" }.join(', ')
  end

  def encode(storage_key)
    storage_key.split('/').map { |segment| ERB::Util.url_encode(segment) }.join('/')
  end

  def create_asset(storage_key = key, width: 1600)
    V7CMS::Asset.create!(filename: File.basename(storage_key), original_filename: File.basename(storage_key),
                         content_type: 'image/jpeg', file_size: 10, storage_key: storage_key,
                         width: width, height: 900)
  end

  # The hero box is 256px tall below md (768px) and 320px from it; A and B are
  # the widths an image needs to cover it at each height.
  def hero_sizes(small, large)
    "(max-width: 767px) max(100vw, #{small}px), (max-width: 896px) max(100vw, #{large}px), max(896px, #{large}px)"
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
      %w[w480 w960 w1280].each { |s| touch_copy(s) }

      expect(img(host.responsive_content(%(<img src="/upload/#{key}">)))['srcset'])
        .to eq(%w[w480 w960 w1280].map { |s| "/upload/_sized/#{s}/#{key} #{s[1..]}w" }.join(', '))
    end

    it 'leaves the tag unchanged when only some widths exist for a wide original' do
      create_asset(width: 5760)
      touch_copy('w480')
      html = %(<img src="/upload/#{key}">)

      expect(host.responsive_content(html)).to equal(html)
    end

    it 'gives w480 and the original for an 800 px original with w480 present' do
      create_asset(width: 800)
      touch_copy('w480')

      expect(img(host.responsive_content(%(<img src="/upload/#{key}">)))['srcset'])
        .to eq("/upload/_sized/w480/#{key} 480w, /upload/#{key} 800w")
    end

    describe 'the displayed width of the original' do
      def write_png_header(storage_key, width, height)
        path = File.join(base, storage_key)
        FileUtils.mkdir_p(File.dirname(path))
        File.binwrite(path, "\x89PNG\r\n\x1a\n".b + [13].pack('N') + 'IHDR'.b + [width, height].pack('NN') + "\x08\x02\x00\x00\x00".b)
      end

      def srcset_of(html = %(<img src="/upload/#{key}">))
        img(host.responsive_content(html))
      end

      it 'caps sizes at the width of a 600 px original, with the original in the srcset' do
        create_asset(width: 600)
        touch_copy('w480')
        tag = srcset_of

        expect(tag['sizes']).to eq('(max-width: 600px) 100vw, 600px')
        expect(tag['srcset']).to eq("/upload/_sized/w480/#{key} 480w, /upload/#{key} 600w")
      end

      it 'keeps the 896 sizes for an original wider than the column' do
        create_asset(width: 5760)
        touch_widths

        expect(srcset_of['sizes']).to eq(sizes_attr)
        expect(srcset_of['srcset']).to eq(widths_srcset)
      end

      it 'keeps the 896 sizes for an original exactly 896 wide' do
        create_asset(width: 896)
        touch_copy('w480')

        expect(srcset_of['sizes']).to eq(sizes_attr)
      end

      it 'reads the width from the file when there is no asset record' do
        write_png_header(key, 700, 400)
        touch_copy('w480')
        tag = srcset_of

        expect(tag['sizes']).to eq('(max-width: 700px) 100vw, 700px')
        expect(tag['srcset']).to eq("/upload/_sized/w480/#{key} 480w, /upload/#{key} 700w")
      end

      it 'reads the width from the file when the record has none' do
        asset = create_asset(width: 1)
        asset.update_columns(width: nil, height: nil)
        write_png_header(key, 1600, 900)
        touch_widths

        expect(srcset_of['srcset']).to eq(widths_srcset)
      end

      it 'needs every narrower width to exist, using the file width when there is no record' do
        write_png_header(key, 1600, 900)
        html = %(<img src="/upload/#{key}">)
        touch_copy('w960')
        touch_copy('w1280')
        expect(host.responsive_content(html)).to equal(html)

        touch_copy('w480')
        expect(srcset_of['srcset']).to eq(widths_srcset)
      end

      it 'leaves the tag unchanged when the width is unknown, however many copies exist' do
        touch_widths
        html = %(<img src="/upload/#{key}">)
        FileUtils.mkdir_p(File.dirname(File.join(base, key)))
        File.write(File.join(base, key), 'not an image')

        expect(host.responsive_content(html)).to equal(html)
        FileUtils.rm_f(File.join(base, key))
        expect(host.responsive_content(html)).to equal(html)
      end
    end

    it 'keeps loading and decoding that are already set' do
      create_asset
      %w[w480 w960 w1280].each { |s| touch_copy(s) }
      tag = img(host.responsive_content(%(<img src="/upload/#{key}" loading="eager" decoding="sync">)))

      expect([tag['loading'], tag['decoding']]).to eq(%w[eager sync])
    end

    it 'finds files for percent-encoded keys and encodes the srcset urls' do
      spaced = '2025/01/my photo.jpg'
      create_asset(spaced)
      touch_widths(spaced)
      tag = img(host.responsive_content('<img src="/upload/2025/01/my%20photo.jpg">'))

      expect(tag['srcset']).to eq(widths_srcset(spaced))
    end

    it 'finds files for keys written with a literal space' do
      spaced = '2025/01/my photo.jpg'
      create_asset(spaced, width: 600)
      touch_copy('w480', spaced)
      tag = img(host.responsive_content('<img src="/upload/2025/01/my photo.jpg">'))

      expect(tag['srcset']).to eq('/upload/_sized/w480/2025/01/my%20photo.jpg 480w, /upload/2025/01/my%20photo.jpg 600w')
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

    describe 'leaving the rest of the content alone' do
      let(:added) { / (?:srcset|sizes|loading|decoding)="[^"]*"/ }

      before do
        create_asset
        touch_widths
      end

      def img_tag
        %(<img src="/upload/#{key}">)
      end

      def changed(html)
        host.responsive_content(html)
      end

      {
        'inline svg viewBox' => '<svg viewBox="0 0 10 10"><path d="M0 0"/></svg>',
        'mixed-case data attribute' => '<p data-A="1" DATA-b=\'2\'>x</p>',
        'video source' => '<video controls><source src="/a.mp4" type="video/mp4"></video>',
        'nbsp entity' => '<p>a&nbsp;b</p>',
        'escaped quotes' => '<a title="say &quot;hi&quot;" href=x>y</a>',
        'non-qualifying sibling' => '<img  src="/upload/other.jpg"  alt = "o">',
        'bare ampersand' => '<p>fish & chips</p>',
        'non-ascii text' => "<p>caf\u00e9 \u2014 \u00fc</p>",
        'iframe' => '<iframe src="https://x.test/e" allowfullscreen></iframe>',
        'self-closing br' => '<p>a<br/>b</p>'
      }.each do |name, other|
        it "changes only the image tag next to #{name}" do
          html = "#{other}<p>#{img_tag}</p>#{other}"
          out = changed(html)

          expect(out).not_to eq(html)
          expect(out.gsub(added, '')).to eq(html)
        end
      end

      it 'handles the source-then-img case inside a video' do
        html = %(<video><source src="/a.mp4"><img src="/upload/#{key}"></video><p>after</p>)

        expect(changed(html).gsub(added, '')).to eq(html)
      end

      it 'copes with ">" inside a quoted alt' do
        html = %(<img src="/upload/#{key}" alt="a > b">)
        out = changed(html)

        expect(out).to start_with(%(<img src="/upload/#{key}" alt="a > b" srcset=))
        expect(out.gsub(added, '')).to eq(html)
      end

      it 'keeps a self-closing tag self-closing' do
        out = changed(%(<img src="/upload/#{key}" />))

        expect(out).to end_with(%( decoding="async" />))
        expect(out.gsub(added, '')).to eq(%(<img src="/upload/#{key}" />))
      end

      it 'handles uppercase tags and single-quoted or unquoted src' do
        ["<IMG SRC=\"/upload/#{key}\">", "<img src='/upload/#{key}'>", "<img src=/upload/#{key}>"].each do |html|
          out = changed(html)
          expect(out).to include('srcset="/upload/_sized/w480/'), html
          expect(out.gsub(added, '')).to eq(html)
        end
      end

      it 'is not fooled by a stray quote in an unquoted attribute value' do
        create_asset('2025/01/b.jpg')
        %w[w480 w960 w1280].each { |s| touch_copy(s, '2025/01/b.jpg') }
        html = %(<p><img src=/upload/a.jpg alt=it's></p><p>Don't <a href="/x">link</a></p>) +
               %(<p><img src="/upload/2025/01/b.jpg"></p>)
        out = Nokogiri::HTML.fragment(host.responsive_content(html))

        expect(out.at('a').attributes.keys).to eq(['href'])
        expect(out.css('img').first['srcset']).to be_nil
        expect(out.css('img').last['srcset']).to include('_sized/w480/2025/01/b.jpg 480w')
      end

      it 'never looks inside another tag\'s quoted attribute, and still changes a real image after it' do
        html = %(<div data-example="<img src='/upload/#{key}'>"></div>)
        expect(changed(html)).to equal(html)

        both = %(#{html}<p>#{img_tag}</p><span title='<img src="/upload/#{key}">'></span>)
        out = changed(both)
        expect(out).to eq(%(#{html}<p>#{img_tag.chomp('>')} #{changed(img_tag)[/srcset.*(?=>)/]}></p>) +
                          %(<span title='<img src="/upload/#{key}">'></span>))
      end

      it 'does not treat a tag whose name only starts with img as an image' do
        html = %(<img-card src="/upload/#{key}"></img-card>)

        expect(changed(html)).to equal(html)
      end

      it 'leaves the exact stray-quote markup unchanged when nothing qualifies' do
        html = %(<p><img src=/upload/a.jpg alt=it's></p><p>Don't <a href="/x">link</a></p>)

        expect(host.responsive_content(html)).to equal(html)
      end

      it 'does not add a second loading or sizes attribute' do
        out = changed(%(<img src="/upload/#{key}" LOADING="eager" sizes="50vw">))

        expect(out.scan(/loading=/i).size).to eq(1)
        expect(out.scan('sizes=').size).to eq(1)
      end

      it 'leaves an img inside a comment, script, style, textarea or template alone' do
        html = ["<!-- #{img_tag} -->", "<script>var a='#{img_tag}';</script>", "<style>/* #{img_tag} */</style>",
                "<textarea>#{img_tag}</textarea>", "<template>#{img_tag}</template>", '<!-- unclosed',].join

        expect(changed(html)).to equal(html)
      end

      %w[script style textarea template].each do |name|
        it "leaves alone an img in a quoted attribute of the opening #{name} tag, closing tag included" do
          html = %(<#{name} data-example="</#{name}><img src='/upload/#{key}'>">console.log(1);</#{name}>)

          expect(changed(html)).to equal(html)
        end
      end

      it 'still changes an image that follows a comment or script' do
        html = "<!-- #{img_tag} --><script>1</script>#{img_tag}"

        expect(changed(html)).to eq("<!-- #{img_tag} --><script>1</script>#{img_tag.chomp('>')} " \
                                    "#{changed(img_tag)[/srcset.*(?=>)/]}>")
      end
    end

    describe 'keys that cannot be looked at' do
      it 'leaves an image whose key has a NUL byte unchanged' do
        html = '<img src="/upload/%00x.jpg">'

        expect(host.responsive_content(html)).to equal(html)
      end

      it 'does not fail the content when one image raises, and still handles the others' do
        create_asset
        touch_widths
        allow(V7CMS::ImageVariants).to receive(:existing).and_call_original
        allow(V7CMS::ImageVariants).to receive(:existing).with('2025/01/bad.jpg').and_raise(SystemCallError.new('boom', 5))
        html = %(<img src="/upload/2025/01/bad.jpg"><img src="/upload/#{key}">)
        out = host.responsive_content(html)

        expect(out).to start_with('<img src="/upload/2025/01/bad.jpg"><img')
        expect(out).to include('srcset=')
      end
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
      touch_widths

      expect(host.responsive_srcset("/upload/#{key}")).to eq(srcset: widths_srcset, sizes: hero_sizes(456, 569))
    end

    it 'treats an absolute url on this site as a local upload' do
      create_asset
      touch_widths

      expect(host.responsive_srcset("https://example.com/upload/#{key}", site_url: 'https://example.com/'))
        .to eq(srcset: widths_srcset, sizes: hero_sizes(456, 569))
      expect(host.responsive_srcset("https://other.test/upload/#{key}", site_url: 'https://example.com')).to be_nil
    end

    it 'gives nil for the hero image when only some widths exist for a wide original' do
      create_asset(width: 5760)
      touch_copy('w480')

      expect(host.responsive_srcset("/upload/#{key}")).to be_nil
    end

    describe 'the fixed-height hero box' do
      def hero_asset(width, height)
        V7CMS::Asset.create!(filename: 'photo.jpg', original_filename: 'photo.jpg', content_type: 'image/jpeg', file_size: 10,
                             storage_key: key, width: width, height: height)
      end

      it 'gives a srcset when width / height is at most 2.8, the box proportions at full width' do
        hero_asset(2800, 1000)
        touch_widths

        expect(host.responsive_srcset("/upload/#{key}")).to eq(srcset: widths_srcset, sizes: hero_sizes(717, 896))
        expect(hero_sizes(717, 896)).to eq('(max-width: 767px) max(100vw, 717px), (max-width: 896px) max(100vw, 896px), max(896px, 896px)')
      end

      it 'sizes a 1600 x 1200 hero for the height of the box at each breakpoint' do
        hero_asset(1600, 1200)
        touch_widths

        expect(host.responsive_srcset("/upload/#{key}")[:sizes])
          .to eq('(max-width: 767px) max(100vw, 342px), (max-width: 896px) max(100vw, 427px), max(896px, 427px)')
      end

      it 'keeps the original, with no srcset, when it is wider than 2.8 times its height' do
        hero_asset(2801, 1000)
        touch_widths

        expect(host.responsive_srcset("/upload/#{key}")).to be_nil
      end

      it 'gives nil when the height cannot be found' do
        hero_asset(1600, 900).update_columns(height: nil)
        touch_widths

        expect(host.responsive_srcset("/upload/#{key}")).to be_nil
      end
    end

    it 'gives nil when there are no width copies or the url is not a plain upload' do
      expect(host.responsive_srcset("/upload/#{key}")).to be_nil
      expect(host.responsive_srcset('https://example.com/a.jpg')).to be_nil
      expect(host.responsive_srcset(nil)).to be_nil
    end

    it 'gives nil for a url with a NUL byte or when the lookup raises' do
      expect(host.responsive_srcset('/upload/%00x.jpg')).to be_nil
      allow(V7CMS::ImageVariants).to receive(:existing).and_raise(SystemCallError.new('boom', 5))

      expect(host.responsive_srcset("/upload/#{key}")).to be_nil
    end
  end

  describe 'players (iframes)' do
    let(:frame) { '<iframe class="ql-video" frameborder="0" allowfullscreen="true" src="https://www.youtube.com/embed/abc"></iframe>' }

    it 'makes an iframe load only when it is scrolled near, changing nothing else' do
      html = "<p>Before</p>#{frame}<p>After</p>"

      expect(host.responsive_content(html)).to eq(html.sub('"></iframe>', '" loading="lazy"></iframe>'))
    end

    it 'leaves an iframe that already says how to load as it is' do
      html = frame.sub('<iframe', '<iframe loading="eager"')

      expect(host.responsive_content(html)).to equal(html)
    end

    it 'leaves iframe code that is text, a comment or inside a script as it is' do
      html = "<p>&lt;iframe src=\"x\"&gt;</p><!-- #{frame} --><script>var a = '#{frame}';</script><p title='<iframe src=x>'>t</p>"

      expect(host.responsive_content(html)).to equal(html)
    end

    it 'leaves an iframe whose srcdoc holds markup, and the markup in it, as they are' do
      html = %(<iframe srcdoc="<iframe src='https://www.youtube.com/embed/abc'></iframe>"></iframe>#{frame})

      expect(host.responsive_content(html)).to eq(html.sub(%r{"></iframe>\z}, '" loading="lazy"></iframe>'))
    end

    it 'does not take text between an iframe and its end tag for a tag' do
      html = '<iframe src="/player">Example: <iframe src="/example"></iframe><p>After</p>'

      expect(host.responsive_content(html)).to eq(html.sub('src="/player">', 'src="/player" loading="lazy">'))
    end

    it 'treats everything after an iframe with no end tag as its text' do
      html = '<iframe src="/player">Example: <iframe src="/example">'

      expect(host.responsive_content(html)).to eq(html.sub('src="/player">', 'src="/player" loading="lazy">'))
    end

    it 'handles images and iframes in the same content' do
      touch_widths
      V7CMS::Asset.create!(filename: 'photo.jpg', original_filename: 'photo.jpg', content_type: 'image/jpeg',
                           file_size: 10, storage_key: key, width: 1600, height: 900)
      out = host.responsive_content(%(<p><img src="/upload/#{key}"></p>#{frame}))

      expect(out).to include('srcset=').and include('" loading="lazy"></iframe>')
    end
  end
end

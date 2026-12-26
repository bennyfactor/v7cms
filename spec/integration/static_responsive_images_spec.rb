# frozen_string_literal: true

require 'spec_helper'
require 'nokogiri'
require 'tmpdir'
require 'fileutils'

RSpec.describe 'Responsive images in built pages', type: :request do
  let(:base) { Dir.mktmpdir('v7cms_responsive_build') }
  let(:key) { '2025/01/photo.jpg' }
  let(:srcset) { "/upload/_sized/w480/#{key} 480w, /upload/_sized/w960/#{key} 960w" }

  def app
    CMS
  end

  before do
    allow(V7CMS::Asset).to receive(:storage_adapter).and_return(V7CMS::Storage::LocalAdapter.new(base_path: base))
    %w[w480 w960].each do |size|
      path = File.join(base, V7CMS::ImageVariants.key_for(size, key))
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, 'x')
    end
    V7CMS::Asset.create!(filename: 'photo.jpg', original_filename: 'photo.jpg', content_type: 'image/jpeg',
                         file_size: 10, storage_key: key, width: 1600, height: 900)
  end

  after { FileUtils.rm_rf(base) }

  def built(relative)
    File.read(File.join(V7CMS::StaticSite.root, relative))
  end

  it 'writes the srcset into a built post' do
    V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: %(<p><img src="/upload/#{key}"></p>)).publish!
    tag = Nokogiri::HTML(built('posts/hello/index.html')).at('article img, .prose img')

    expect([tag['src'], tag['srcset'], tag['loading']]).to eq(["/upload/#{key}", srcset, 'lazy'])
  end

  it 'writes the srcset into a built page and its hero image, keeping the original in share tags' do
    V7CMS::Setting.instance.update!(site_url: 'https://example.com')
    V7CMS::Page.create!(title: 'About', slug: 'about', content: %(<p><img src="/upload/#{key}"></p>),
                        hero_image_url: "https://example.com/upload/#{key}").publish!
    doc = Nokogiri::HTML(built('pages/about/index.html'))
    hero = doc.at('img[alt="About"]')

    expect([hero['srcset'], hero['loading']]).to eq([srcset, nil])
    expect(doc.at('.prose img')['srcset']).to eq(srcset)
    expect(doc.at('meta[property="og:image"]')['content']).to eq("https://example.com/upload/#{key}")
  end

  it 'leaves stored content and the API unchanged' do
    post = V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: %(<p><img src="/upload/#{key}"></p>))
    post.publish!
    env 'rack.session', {}
    get "/api/posts/#{post.id}"

    expect(last_response.body).not_to include('srcset')
    expect(post.reload.content).not_to include('srcset')
  end

  describe 'admin media library thumbnails' do
    let(:html) { File.read(File.expand_path('../../lib/v7cms/public/admin/index.html', __dir__)) }

    let(:js) { File.read(File.expand_path('../../lib/v7cms/public/js/admin.js', __dir__)) }

    it 'uses the square copy when there is one, else the original, with no resize query string' do
      expect(html).not_to match(/asset\.url \+ '\?/)
      expect(html.scan('<img :src="thumbUrl(asset)"').size).to eq(2)
      expect(js).to match(/thumbUrl\(asset\) \{.*?const sq = asset\.variants && asset\.variants\.sq320;\s+if \(!sq\) return asset\.url;/m)
    end

    it 'adds a cache-busting version to the square copy in the admin only' do
      expect(js).to include('`${sq}?v=${stamp}`')
      expect(File.read(File.expand_path('../../lib/v7cms/helpers/responsive_images_helper.rb', __dir__))).not_to include('?v=')
    end
  end
end

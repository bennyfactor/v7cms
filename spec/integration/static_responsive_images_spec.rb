# frozen_string_literal: true

require 'spec_helper'
require 'nokogiri'
require 'tmpdir'
require 'fileutils'

RSpec.describe 'Responsive images in built pages', type: :request do
  let(:base) { Dir.mktmpdir('v7cms_responsive_build') }
  let(:key) { '2025/01/photo.jpg' }
  let(:srcset) { %w[w480 w960 w1280].map { |size| "/upload/_sized/#{size}/#{key} #{size[1..]}w" }.join(', ') }

  def app
    CMS
  end

  before do
    allow(V7CMS::Asset).to receive(:storage_adapter).and_return(V7CMS::Storage::LocalAdapter.new(base_path: base))
    %w[w480 w960 w1280].each do |size|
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

  describe 'on the live site' do
    let(:admin) { V7CMS::User.create!(email: 'a@example.com', name: 'A', provider: 'google_oauth2', uid: '1', admin: true) }
    let(:html) { %(<p><img src="/upload/#{key}"></p>) }

    def tag_in(body)
      Nokogiri::HTML(body).at('.prose img')
    end

    it 'leaves stored content and the API unchanged' do
      post = V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: html)
      post.publish!
      env 'rack.session', { user_id: admin.id }
      get "/api/posts/#{post.id}"

      expect(last_response.status).to eq(200)
      expect(JSON.parse(last_response.body).dig('post', 'content')).to eq(html)
      expect(last_response.body).not_to include('srcset')
      expect(post.reload.content).to eq(html)
    end

    it 'leaves the RSS and Atom feeds without a srcset' do
      V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: html, status: 'ready').publish!

      %w[/feed/rss /feed/atom].each do |path|
        get path
        expect(last_response.status).to eq(200)
        expect(last_response.body).to include("/upload/#{key}")
        expect(last_response.body).not_to include('srcset')
      end
    end

    it 'gives a published post page the srcset' do
      V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: html).publish!
      get '/posts/hello'

      expect(tag_in(last_response.body)['srcset']).to eq(srcset)
    end

    it 'gives the admin draft preview of a post the srcset' do
      V7CMS::Post.create!(title: 'Draft', slug: 'draft', content: html)
      env 'rack.session', { user_id: admin.id }
      get '/posts/draft'

      expect(last_response.status).to eq(200)
      expect(tag_in(last_response.body)['srcset']).to eq(srcset)
    end

    it 'gives a page shown through the catch-all route the srcset' do
      V7CMS::Page.create!(title: 'About', slug: 'about', content: html).publish!
      get '/about'

      expect(last_response.status).to eq(200)
      expect(tag_in(last_response.body)['srcset']).to eq(srcset)
    end

    it 'still renders a post whose image key has a NUL byte' do
      V7CMS::Post.create!(title: 'Nul', slug: 'nul', content: '<p>hi</p><img src="/upload/%00x.jpg">').publish!
      get '/posts/nul'

      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('/upload/%00x.jpg')
    end

    it 'still renders a page whose hero image key has a NUL byte' do
      V7CMS::Setting.instance.update!(site_url: 'https://example.com')
      V7CMS::Page.create!(title: 'Hero', slug: 'hero', content: '<p>x</p>',
                          hero_image_url: 'https://example.com/upload/%00x.jpg').publish!
      get '/pages/hero'

      expect(last_response.status).to eq(200)
    end

    it 'still renders when looking at the disk for one image fails' do
      V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: html).publish!
      allow(File).to receive(:file?).and_call_original
      allow(File).to receive(:file?).with(a_string_including('_sized')).and_raise(SystemCallError.new('boom', 5))
      get '/posts/hello'

      expect(last_response.status).to eq(200)
      expect(tag_in(last_response.body)['src']).to eq("/upload/#{key}")
    end
  end

  describe 'admin media library thumbnails' do
    let(:html) { File.read(File.expand_path('../../lib/v7cms/public/admin/index.html', __dir__)) }

    let(:js) { File.read(File.expand_path('../../lib/v7cms/public/js/admin.js', __dir__)) }

    it 'uses the square copy when there is one, else the original, with no resize query string' do
      expect(html).not_to include("asset.url + '?")
      expect(html.scan('<img :src="thumbUrl(asset)"').size).to eq(2)
      expect(js).to match(/thumbUrl\(asset\) \{.*?const sq = asset\.variants && asset\.variants\.sq320;\s+if \(!sq\) return asset\.url;/m)
    end

    it 'adds a cache-busting version to the square copy in the admin only' do
      expect(js).to include('`${sq}?v=${stamp}`')
      expect(File.read(File.expand_path('../../lib/v7cms/helpers/responsive_images_helper.rb', __dir__))).not_to include('?v=')
    end
  end
end

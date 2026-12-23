# frozen_string_literal: true

require 'spec_helper'
require 'nokogiri'

RSpec.describe 'Canonical and share tags', type: :request do
  let(:site_url) { 'https://example.com' }
  let(:hero) { 'https://cdn.test/hero.jpg' }

  def app
    CMS
  end

  def dynamic(path, headers = {})
    env 'rack.session', {}
    get path, {}, headers
    last_response.body
  end

  def head(path, headers = {})
    Nokogiri::HTML(dynamic(path, headers)).at('head')
  end

  def tags(path, headers = {})
    head(path, headers).css('link[rel=canonical], meta[property], meta[name^="twitter:"]').map(&:to_html)
  end

  def built(relative)
    File.read(File.join(V7CMS::StaticSite.root, relative))
  end

  def meta(node, key)
    node.at("meta[property='#{key}'], meta[name='#{key}']")&.[]('content')
  end

  def publish_post(**attrs)
    V7CMS::Post.create!({ title: 'Hello', slug: 'hello', content: '<p>Post body</p>' }.merge(attrs)).tap(&:publish!)
  end

  def publish_page(**attrs)
    V7CMS::Page.create!({ title: 'About', slug: 'about', content: '<p>Page body</p>' }.merge(attrs)).tap(&:publish!)
  end

  # The model only accepts http(s) URLs, so a stored relative or
  # protocol-relative value (older data) is written onto the version directly.
  def publish_page_with_raw_hero(value)
    page = publish_page
    page.published_version.update_column(:metadata, { hero_image_url: value }.to_json)
  end

  def configure(**attrs)
    V7CMS::Setting.instance.update!(attrs)
  end

  context 'when the site URL is blank' do
    before do
      publish_post
      publish_page(hero_image_url: hero)
    end

    %w[/ /posts/hello /pages/about /about].each do |path|
      it "adds no canonical, og or twitter tags to #{path}" do
        body = dynamic(path)

        expect(body).not_to include('rel="canonical"')
        expect(body).not_to include('og:')
        expect(body).not_to include('twitter:')
      end
    end
  end

  context 'when the site URL is set' do
    before { configure(site_url: site_url, site_title: 'My Site', meta_description: 'About the site') }

    it 'tags the home page' do
      expect(tags('/')).to eq(
        [
          '<link rel="canonical" href="https://example.com/">',
          '<meta property="og:url" content="https://example.com/">',
          '<meta property="og:type" content="website">',
          '<meta property="og:site_name" content="My Site">',
          '<meta property="og:title" content="My Site">',
          '<meta property="og:description" content="About the site">',
          '<meta name="twitter:card" content="summary">',
        ]
      )
    end

    it 'places the tags after the description meta tag' do
      body = dynamic('/')

      expect(body.index('name="description"')).to be < body.index('rel="canonical"')
    end

    it 'tags a post as an article with a summary card' do
      publish_post(content: '<p>Post body</p>')

      expect(tags('/posts/hello')).to eq(
        [
          '<link rel="canonical" href="https://example.com/posts/hello">',
          '<meta property="og:url" content="https://example.com/posts/hello">',
          '<meta property="og:type" content="article">',
          '<meta property="og:site_name" content="My Site">',
          '<meta property="og:title" content="Hello">',
          '<meta property="og:description" content="Post body">',
          '<meta name="twitter:card" content="summary">',
        ]
      )
    end

    it 'tags a standard page with its hero image and a large card' do
      publish_page(hero_image_url: hero)

      expect(tags('/pages/about')).to eq(
        [
          '<link rel="canonical" href="https://example.com/pages/about">',
          '<meta property="og:url" content="https://example.com/pages/about">',
          '<meta property="og:type" content="website">',
          '<meta property="og:site_name" content="My Site">',
          '<meta property="og:title" content="About">',
          '<meta property="og:description" content="Page body">',
          '<meta property="og:image" content="https://cdn.test/hero.jpg">',
          '<meta name="twitter:card" content="summary_large_image">',
        ]
      )
    end

    it 'makes a site-relative hero image absolute with the site URL' do
      publish_page_with_raw_hero('/upload/x.jpg')

      page = head('/pages/about')

      expect(meta(page, 'og:image')).to eq('https://example.com/upload/x.jpg')
      expect(meta(page, 'twitter:card')).to eq('summary_large_image')
    end

    it 'leaves an absolute http hero image unchanged' do
      publish_page(hero_image_url: 'http://cdn.test/y.jpg')

      expect(meta(head('/pages/about'), 'og:image')).to eq('http://cdn.test/y.jpg')
    end

    it 'emits no image and a summary card for a protocol-relative hero image' do
      publish_page_with_raw_hero('//cdn.test/z.jpg')

      page = head('/pages/about')

      expect(page.at('meta[property="og:image"]')).to be_nil
      expect(meta(page, 'twitter:card')).to eq('summary')
    end

    it 'uses the site title for the home page og:title and leaves the title element alone' do
      page = head('/')

      expect(meta(page, 'og:title')).to eq('My Site')
      expect(page.at('title').text).to include('v7cms')
    end

    it 'adds no canonical or share tags to a theme preview' do
      publish_page

      ['/?theme_preview=1', '/api/theme/preview', '/api/theme/preview?page=/pages/about'].each do |path|
        body = dynamic(path)

        expect(body).not_to include('rel="canonical"'), "canonical in #{path}"
        expect(body).not_to include('og:'), "og in #{path}"
        expect(body).not_to include('twitter:'), "twitter in #{path}"
      end
    end

    it 'uses a summary card and no image tag for a page without a hero image' do
      publish_page

      page = head('/pages/about')

      expect(page.at('meta[property="og:image"]')).to be_nil
      expect(meta(page, 'twitter:card')).to eq('summary')
    end

    it 'tags a layout page' do
      publish_page(title: 'Blog', slug: 'blog', page_type: 'blog_list', content_source: 'posts', content: '')

      page = head('/pages/blog')

      expect(page.at('link[rel=canonical]')['href']).to eq('https://example.com/pages/blog')
      expect(meta(page, 'og:type')).to eq('website')
      expect(meta(page, 'og:title')).to eq('Blog')
      expect(meta(page, 'og:description')).to eq('About the site')
    end

    it 'tags a nested page with its full path' do
      parent = publish_page(title: 'Parent', slug: 'parent')
      publish_page(title: 'Child', slug: 'child', parent_id: parent.id)

      expect(head('/pages/parent/child').at('link[rel=canonical]')['href'])
        .to eq('https://example.com/pages/parent/child')
    end

    it 'percent-encodes a post slug in the canonical URL' do
      publish_post(title: 'Odd', slug: 'a b&c')

      body = dynamic('/posts/a%20b%26c')

      expect(Nokogiri::HTML(body).at('link[rel=canonical]')['href']).to eq('https://example.com/posts/a%20b%26c')
    end

    it 'gives the vanity URL the /pages/ canonical and the same body' do
      publish_page(hero_image_url: hero)

      vanity = dynamic('/about')

      expect(Nokogiri::HTML(vanity).at('link[rel=canonical]')['href']).to eq('https://example.com/pages/about')
      expect(vanity).to eq(dynamic('/pages/about'))
    end

    it 'does not change when the request has a different host' do
      publish_post
      publish_page

      %w[/ /posts/hello /pages/about /about].each do |path|
        expect(tags(path, 'HTTP_HOST' => 'elsewhere.test')).to eq(tags(path))
        expect(tags(path, 'HTTP_HOST' => 'elsewhere.test')).not_to be_empty
      end
    end

    it 'adds no canonical tag to the 404 page' do
      body = dynamic('/posts/missing')

      expect(last_response.status).to eq(404)
      expect(body).not_to include('rel="canonical"')
      expect(body).not_to include('og:')
    end

    it 'adds no canonical tag to a form page' do
      V7CMS::Form.create!(name: 'Contact', slug: 'contact', published: true)

      body = dynamic('/forms/contact')

      expect(last_response.status).to eq(200)
      expect(body).not_to include('rel="canonical"')
      expect(body).not_to include('og:')
    end
  end

  context 'when values contain markup' do
    it 'escapes the site and post titles' do
      configure(site_url: site_url, site_title: 'Q "T" <i>')
      publish_post(title: 'Say "hi" <b>')

      body = dynamic('/posts/hello')
      page = Nokogiri::HTML(body)

      expect(body).to include('<meta property="og:site_name" content="Q &quot;T&quot; &lt;i&gt;">')
      expect(body).to include('<meta property="og:title" content="Say &quot;hi&quot; &lt;b&gt;">')
      expect(meta(page, 'og:title')).to eq('Say "hi" <b>')
      expect(meta(page, 'og:site_name')).to eq('Q "T" <i>')
    end
  end

  context 'with draft edits' do
    before { configure(site_url: site_url) }

    it 'keeps the post tags until the edit is published' do
      post = publish_post
      before = tags('/posts/hello')

      post.update!(title: 'Draft title', content: '<p>Draft body</p>')
      expect(tags('/posts/hello')).to eq(before)

      post.publish!
      expect(tags('/posts/hello')).not_to eq(before)
      expect(meta(head('/posts/hello'), 'og:title')).to eq('Draft title')
    end

    it 'keeps the page tags until the edit is published' do
      page = publish_page(hero_image_url: hero)
      before = tags('/pages/about')

      page.update!(title: 'Draft title', content: '<p>Draft body</p>', hero_image_url: 'https://cdn.test/new.jpg')
      expect(tags('/pages/about')).to eq(before)

      page.publish!
      after = head('/pages/about')
      expect(meta(after, 'og:title')).to eq('Draft title')
      expect(meta(after, 'og:image')).to eq('https://cdn.test/new.jpg')
    end
  end

  context 'with a built site' do
    before { configure(site_url: site_url) }

    it 'builds a post with the same tags as the dynamic response' do
      publish_post

      expect(built('posts/hello/index.html')).to include('<link rel="canonical" href="https://example.com/posts/hello">')
      expect(built('posts/hello/index.html')).to eq(dynamic('/posts/hello'))
    end

    it 'builds a page with the same tags as the dynamic response' do
      publish_page(hero_image_url: hero)

      expect(built('pages/about/index.html')).to include('<meta property="og:image" content="https://cdn.test/hero.jpg">')
      expect(built('pages/about/index.html')).to eq(dynamic('/about'))
    end
  end

  context 'when the site URL changes' do
    def canonicals
      %w[posts/hello/index.html pages/about/index.html].map do |relative|
        built(relative)[/<link rel="canonical" href="([^"]*)">/, 1]
      end
    end

    it 'rebuilds the post and page with exactly the canonical for each step', :aggregate_failures do
      publish_post
      publish_page

      expect(canonicals).to eq([nil, nil])

      configure(site_url: 'https://example.com')
      expect(canonicals).to eq(['https://example.com/posts/hello', 'https://example.com/pages/about'])

      configure(site_url: 'https://example.org:8443')
      expect(canonicals).to eq(['https://example.org:8443/posts/hello', 'https://example.org:8443/pages/about'])

      configure(site_url: '')
      expect(canonicals).to eq([nil, nil])
      expect(built('posts/hello/index.html')).not_to include('og:')
      expect(built('pages/about/index.html')).not_to include('twitter:')
    end
  end

  context 'with the site_url column missing (before the migration)' do
    before do
      allow(V7CMS::Setting).to receive(:site_url_column?).and_return(false)
      allow(V7CMS::Setting.instance).to receive(:site_url).and_raise(NoMethodError, 'site_url')
      publish_post
      publish_page
    end

    it 'renders pages without canonical tags' do
      %w[/ /posts/hello /pages/about].each do |path|
        dynamic(path)

        expect(last_response.status).to eq(200)
        expect(last_response.body).not_to include('rel="canonical"')
      end
    end

    it 'serves the feeds from the request host' do
      dynamic('/feed/rss')

      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('http://example.org/posts/hello')
    end

    it 'answers 404 for the sitemap' do
      dynamic('/sitemap.xml')

      expect(last_response.status).to eq(404)
    end

    it 'builds no feeds or sitemap' do
      expect(V7CMS::StaticSite::Manifest.feed_paths).to eq([])
    end
  end
end

# frozen_string_literal: true

require 'spec_helper'
require 'nokogiri'

RSpec.describe 'Static page parity', type: :request do
  def built(relative)
    File.read(File.join(V7CMS::StaticSite.root, relative))
  end

  def doc(relative)
    Nokogiri::HTML(built(relative))
  end

  def publish_post(**attrs)
    V7CMS::Post.create!({ title: 'Hello', slug: 'hello', content: '<p>Body</p>' }.merge(attrs)).tap(&:publish!)
  end

  def publish_page(**attrs)
    V7CMS::Page.create!({ title: 'About', slug: 'about', content: '<p>Body</p>' }.merge(attrs)).tap(&:publish!)
  end

  describe 'head text' do
    let(:quoted_title) { 'Say "hello" <b>' }
    let(:quoted_content) { '<p>She said "hi" & left</p>' }

    it 'escapes a post title in the title tag' do
      publish_post(title: quoted_title, content: quoted_content)

      expect(built('posts/hello/index.html')).to include('<title>Say &quot;hello&quot; &lt;b&gt; - ')
      expect(doc('posts/hello/index.html').at('title').text).to start_with(quoted_title)
    end

    it 'escapes the description taken from a post' do
      publish_post(title: quoted_title, content: quoted_content)

      expect(built('posts/hello/index.html')).to include('&quot;hi&quot; &amp; left')
      expect(doc('posts/hello/index.html').at('meta[name=description]')['content']).to eq('She said "hi" & left')
    end

    it 'does not double escape an entity already in the content' do
      publish_post(content: '<p>Fish &amp; chips</p>')

      expect(doc('posts/hello/index.html').at('meta[name=description]')['content']).to eq('Fish & chips')
    end

    it 'escapes a page title in the title tag' do
      publish_page(title: quoted_title, slug: 'quoted')

      expect(built('pages/quoted/index.html')).to include('<title>Say &quot;hello&quot; &lt;b&gt; - ')
      expect(doc('pages/quoted/index.html').at('title').text).to start_with(quoted_title)
    end

    it 'escapes the description taken from a page' do
      publish_page(content: quoted_content)

      expect(built('pages/about/index.html')).to include('&quot;hi&quot; &amp; left')
      expect(doc('pages/about/index.html').at('meta[name=description]')['content']).to eq('She said "hi" & left')
    end

    it 'escapes the site title, keywords and author where they are printed' do
      V7CMS::Setting.instance.update!(site_title: 'Q "T" <i>', meta_keywords: 'a "b", <c>', site_author: 'Al "B" <C>')
      publish_post

      page = doc('posts/hello/index.html')

      expect(page.at('title').text).to eq('Hello - Q "T" <i>')
      expect(page.at('meta[name=keywords]')['content']).to eq('a "b", <c>')
      expect(page.at('meta[name=author]')['content']).to eq('Al "B" <C>')
    end

    it 'escapes the site title in the feed link titles' do
      V7CMS::Setting.instance.update!(site_title: 'Q "T" <i>')
      publish_post

      page = doc('posts/hello/index.html')

      expect(page.at('link[type="application/rss+xml"]')['title']).to eq('Q "T" <i> RSS Feed')
      expect(page.at('link[type="application/atom+xml"]')['title']).to eq('Q "T" <i> Atom Feed')
    end
  end

  describe 'page hero image' do
    it 'prints the hero image with its source and the escaped title as alt text' do
      publish_page(title: 'Say "hello"', hero_image_url: 'https://cdn.test/a.jpg?x=1&y=2')

      image = doc('pages/about/index.html').at('article img')

      expect(image['src']).to eq('https://cdn.test/a.jpg?x=1&y=2')
      expect(image['alt']).to eq('Say "hello"')
      expect(built('pages/about/index.html')).to include('alt="Say &quot;hello&quot;"', 'x=1&amp;y=2')
    end

    it 'has no hero image without a hero image url' do
      publish_page

      expect(doc('pages/about/index.html').at('article img')).to be_nil
    end
  end

  describe 'host-free output' do
    it 'links the feeds with root-relative hrefs in a built post' do
      publish_post

      page = doc('posts/hello/index.html')

      expect(page.at('link[type="application/rss+xml"]')['href']).to eq('/feed/rss')
      expect(page.at('link[type="application/atom+xml"]')['href']).to eq('/feed/atom')
    end

    it 'links the feeds with root-relative hrefs in a built page' do
      publish_page

      page = doc('pages/about/index.html')

      expect(page.at('link[type="application/rss+xml"]')['href']).to eq('/feed/rss')
      expect(page.at('link[type="application/atom+xml"]')['href']).to eq('/feed/atom')
    end

    it 'builds the share tags from the site URL, not the mock request host' do
      V7CMS::Setting.instance.update!(site_url: 'https://example.com')
      publish_post
      publish_page

      expect(doc('posts/hello/index.html').at('link[rel=canonical]')['href']).to eq('https://example.com/posts/hello')
      expect(doc('pages/about/index.html').at('meta[property="og:url"]')['content'])
        .to eq('https://example.com/pages/about')
    end

    it 'leaks neither the mock request host nor localhost into a built post or page' do
      publish_post
      publish_page

      %w[posts/hello pages/about].each do |dir|
        expect(built("#{dir}/index.html")).not_to include('example.org', 'localhost')
      end
    end
  end

  describe 'description fallback' do
    it 'uses the site description for a post with no text' do
      V7CMS::Setting.instance.update!(meta_description: 'About "this" site')
      publish_post(content: '<img src="/a.png">')

      expect(doc('posts/hello/index.html').at('meta[name=description]')['content']).to eq('About "this" site')
    end

    it 'uses the site description for a page with only whitespace and tags' do
      V7CMS::Setting.instance.update!(meta_description: 'About "this" site')
      publish_page(content: "<p> </p>\n")

      expect(doc('pages/about/index.html').at('meta[name=description]')['content']).to eq('About "this" site')
    end

    it 'cuts the description from the content at 151 characters' do
      publish_page(content: "<p>#{'a' * 300}</p>")

      expect(doc('pages/about/index.html').at('meta[name=description]')['content']).to eq('a' * 151)
    end
  end

  describe 'description from decoded text' do
    let(:entity_content) { '<p>Fish&nbsp;and chips &hellip; it&rsquo;s good</p>' }

    it 'decodes named entities in a post' do
      publish_post(content: entity_content)

      expect(doc('posts/hello/index.html').at('meta[name=description]')['content']).to eq('Fish and chips … it’s good')
    end

    it 'decodes named entities in a page' do
      publish_page(content: entity_content)

      expect(doc('pages/about/index.html').at('meta[name=description]')['content']).to eq('Fish and chips … it’s good')
    end

    it 'treats a non-breaking space as blank and uses the site description' do
      V7CMS::Setting.instance.update!(meta_description: 'About this site')
      publish_page(content: '<p>&nbsp;</p>')

      expect(doc('pages/about/index.html').at('meta[name=description]')['content']).to eq('About this site')
    end

    it 'does not cut an entity in half' do
      publish_page(content: "<p>#{'a' * 148}&amp;bbbb</p>")

      expect(doc('pages/about/index.html').at('meta[name=description]')['content']).to eq("#{'a' * 148}&bb")
    end
  end
end

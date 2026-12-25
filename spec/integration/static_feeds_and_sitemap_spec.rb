# frozen_string_literal: true

require 'spec_helper'
require 'active_support/testing/time_helpers'

RSpec.describe 'Static feeds and sitemap', type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let(:files) { { '/feed/rss' => 'feed/rss.built', '/feed/atom' => 'feed/atom.built', '/sitemap.xml' => 'sitemap.built' } }

  let(:root) { V7CMS::StaticSite.root }

  def app
    CMS
  end

  def file(relative)
    File.join(root, relative)
  end

  def built(relative)
    File.read(file(relative))
  end

  def built?(relative)
    File.exist?(file(relative))
  end

  def dynamic(path)
    env 'rack.session', {}
    get path, {}, { 'HTTP_HOST' => 'elsewhere.test' }
    last_response.body
  end

  def publish_post(title:, slug:)
    V7CMS::Post.create!(title: title, slug: slug, content: '<p>Body text</p>').tap(&:publish!)
  end

  def expect_built_to_match_dynamic
    files.each do |path, relative|
      expect(built(relative)).to eq(dynamic(path)), "expected #{relative} to equal the response for #{path}"
    end
  end

  def snapshot
    files.values.to_h { |relative| [relative, built(relative)] }
  end

  context 'with the site URL set and no published post' do
    before { V7CMS::Setting.instance.update!(site_url: 'https://example.com') }

    def feed_bodies
      %w[/feed/rss /feed/atom].map { |path| dynamic(path) }
    end

    it 'does not depend on the clock' do
      first = nil
      travel_to(Time.utc(2031, 1, 1)) { first = feed_bodies }
      second = nil
      travel_to(Time.utc(2032, 6, 1)) { second = feed_bodies }

      expect(second).to eq(first)
      expect(first.join).not_to include('2031', '2032')
    end

    it 'builds files equal to the dynamic bodies' do
      travel_to(Time.utc(2031, 1, 1)) { feed_bodies }

      expect(built('feed/rss.built')).to eq(dynamic('/feed/rss'))
      expect(built('feed/atom.built')).to eq(dynamic('/feed/atom'))
    end

    it 'stays clock-independent after the last post is unpublished' do
      post = publish_post(title: 'Only post', slug: 'only')
      post.unpublish!
      first = nil
      travel_to(Time.utc(2031, 1, 1)) { first = feed_bodies }
      second = nil
      travel_to(Time.utc(2032, 6, 1)) { second = feed_bodies }

      expect(second).to eq(first)
      expect(built('feed/rss.built')).to eq(first[0])
      expect(built('feed/atom.built')).to eq(first[1])
    end
  end

  context 'with the site URL set' do
    let!(:post_record) { publish_post(title: 'Original title', slug: 'original') }

    before { V7CMS::Setting.instance.update!(site_url: 'https://example.com') }

    it 'builds each file byte-identical to the dynamic response, with the stored site URL' do
      publish_post(title: 'Second story', slug: 'second')

      expect_built_to_match_dynamic
      expect(built('feed/rss.built')).to include('https://example.com/posts/second', '<rss version="2.0"')
      expect(built('feed/atom.built')).to include('https://example.com/posts/second', 'http://www.w3.org/2005/Atom')
      expect(built('sitemap.built')).to include('<loc>https://example.com/posts/second</loc>', '<urlset')
      expect(snapshot.values.join).not_to include('elsewhere.test')
    end

    it 'adds a newly published post' do
      publish_post(title: 'Brand new story', slug: 'brand-new')

      expect(built('feed/rss.built')).to include('Brand new story')
      expect(built('feed/atom.built')).to include('Brand new story')
      expect(built('sitemap.built')).to include('/posts/brand-new')
      expect_built_to_match_dynamic
    end

    it 'shows the new title when a post is edited and republished' do
      post_record.update!(title: 'Retitled story', content: '<p>New body</p>')
      post_record.publish!

      expect(built('feed/rss.built')).to include('Retitled story', 'New body')
      expect(built('feed/atom.built')).to include('Retitled story', 'New body')
      expect(built('feed/rss.built')).not_to include('Original title')
      expect_built_to_match_dynamic
    end

    it 'drops a post when it is unpublished' do
      post_record.unpublish!

      expect(snapshot.values.join).not_to include('Original title', '/posts/original')
      expect_built_to_match_dynamic
    end

    it 'drops a post when it is deleted' do
      post_record.destroy!

      expect(snapshot.values.join).not_to include('Original title', '/posts/original')
      expect_built_to_match_dynamic
    end

    it 'links a post at its new slug when the slug changes' do
      post_record.update!(slug: 'renamed')

      expect(snapshot.values.join).to include('/posts/renamed')
      expect(snapshot.values.join).not_to include('/posts/original')
      expect_built_to_match_dynamic
    end

    it 'leaves all three files byte-identical when a published post gets a saved draft edit' do
      before = snapshot

      post_record.update!(title: 'Draft only title', content: '<p>Draft only body</p>')

      expect(snapshot).to eq(before)
      expect(snapshot.values.join).not_to include('Draft only')
    end

    it 'lists a page in the sitemap once it is published, and drops it when unpublished' do
      page = V7CMS::Page.create!(title: 'About', slug: 'about', content: '<p>About</p>')
      expect(built('sitemap.built')).not_to include('/pages/about')

      page.publish!
      expect(built('sitemap.built')).to include('<loc>https://example.com/pages/about</loc>')
      expect_built_to_match_dynamic

      page.unpublish!
      expect(built('sitemap.built')).not_to include('/pages/about')
      expect_built_to_match_dynamic
    end

    it 'rebuilds the files with the site title when the settings change' do
      V7CMS::Setting.instance.update!(site_title: 'Renamed Site')

      expect(built('feed/rss.built')).to include('Renamed Site')
      expect(built('feed/atom.built')).to include('Renamed Site')
      expect_built_to_match_dynamic
    end

    it 'does not build the feeds or sitemap for a tag or a comment' do
      tag = V7CMS::Tag.create!(name: 'News')
      before = snapshot
      paths = []
      allow(V7CMS::StaticSite::Renderer).to receive(:render).and_wrap_original do |original, path|
        paths << path
        original.call(path)
      end

      post_record.tags << tag
      post_record.comments.create!(author_name: 'Ann', author_email: 'ann@example.com', content: 'Hi')

      expect(paths & files.keys).to be_empty
      expect(snapshot).to eq(before)
    end

    it 'replaces the links when the site URL changes' do
      V7CMS::Setting.instance.update!(site_url: 'https://new.example.org')

      expect(snapshot.values.join).to include('https://new.example.org/posts/original')
      expect(snapshot.values.join).not_to include('https://example.com')
      expect_built_to_match_dynamic
    end

    it 'removes the files when the site URL is cleared, and builds them again when it is set' do
      V7CMS::Setting.instance.update!(site_url: '')

      expect(files.values.map { |relative| built?(relative) }).to all(be(false))
      expect(Dir.exist?(file('feed'))).to be(false)
      expect(built?('index.html')).to be(true)

      V7CMS::Setting.instance.update!(site_url: 'https://example.com')

      expect(files.values.map { |relative| built?(relative) }).to all(be(true))
      expect_built_to_match_dynamic
    end
  end

  context 'when the builder root is the public folder the app serves static files from' do
    around do |example|
      previous = CMS.public_folder
      CMS.set :public_folder, root
      example.run
    ensure
      CMS.set :public_folder, previous
    end

    before { V7CMS::Setting.instance.update!(site_url: 'https://example.com') }

    def paths_to_files
      %w[/feed/rss /feed/atom /sitemap.xml].to_h { |path| [path, V7CMS::StaticSite::Manifest.file_for(path)] }
    end

    it 'keeps the built feeds and sitemap current after a second post is published' do
      publish_post(title: 'First story', slug: 'first')
      V7CMS::StaticSite.build_all
      publish_post(title: 'Second story', slug: 'second')
      V7CMS::StaticSite.build_all

      paths_to_files.each_value do |relative|
        expect(built(relative)).to include('/posts/second'), "expected #{relative} to list the second post"
      end
    end

    it 'answers a request with a query string from the app, not from a built file' do
      publish_post(title: 'First story', slug: 'first')
      V7CMS::StaticSite.build_all
      publish_post(title: 'Second story', slug: 'second')

      env 'rack.session', {}
      get '/feed/rss?x=1'
      expect(last_response.body).to include('/posts/second')
    end

    it 'serves a published page with the slug sitemap at /sitemap' do
      publish_post(title: 'First story', slug: 'first')
      V7CMS::Page.create!(title: 'Sitemap', slug: 'sitemap', content: '<p>Our sitemap page</p>').publish!
      V7CMS::StaticSite.build_all

      env 'rack.session', {}
      get '/sitemap'
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('Our sitemap page')
    end
  end

  context 'with the site URL blank' do
    it 'builds none of the three files, and the app still answers the feeds from the request host' do
      publish_post(title: 'A story', slug: 'a-story')
      V7CMS::StaticSite.build_all

      expect(files.values.map { |relative| built?(relative) }).to all(be(false))
      env 'rack.session', {}
      get '/feed/rss', {}, { 'HTTP_HOST' => 'elsewhere.test' }
      expect(last_response.body).to include('http://elsewhere.test/posts/a-story')
      get '/sitemap.xml'
      expect(last_response.status).to eq(404)
      expect(last_response.body).to include('Page Not Found')
    end

    it 'removes stale built files on the next full build' do
      publish_post(title: 'A story', slug: 'a-story')
      V7CMS::Setting.instance.update_columns(site_url: 'https://example.com')
      V7CMS::StaticSite.build_all
      expect(files.values.map { |relative| built?(relative) }).to all(be(true))

      V7CMS::Setting.instance.update_columns(site_url: '')
      V7CMS::Setting.clear_cache!
      result = V7CMS::StaticSite.build_all

      expect(files.values.map { |relative| built?(relative) }).to all(be(false))
      expect(result[:removed]).to include('feed/rss.built', 'feed/atom.built', 'sitemap.built')
    end

    it 'builds the files on the next full build once the site URL is set' do
      publish_post(title: 'A story', slug: 'a-story')
      V7CMS::Setting.instance.update_columns(site_url: 'https://example.com')
      V7CMS::Setting.clear_cache!

      result = V7CMS::StaticSite.build_all

      expect(result[:built]).to include('/feed/rss', '/feed/atom', '/sitemap.xml')
      expect_built_to_match_dynamic
    end
  end

  describe 'a custom redirect for /sitemap.xml' do
    before { V7CMS::Setting.instance.update!(site_url: 'https://example.com') }

    it 'removes the built sitemap while the redirect exists and builds it again once it is gone' do
      publish_post(title: 'A story', slug: 'a-story')
      expect(built?('sitemap.built')).to be(true)

      redirect = V7CMS::Redirect.create!(short_path: '/sitemap.xml', target_path: '/elsewhere')
      expect(built?('sitemap.built')).to be(false)

      redirect.destroy!
      expect(built('sitemap.built')).to include('https://example.com/posts/a-story')
    end

    it 'builds the sitemap again when the redirect is moved to another path' do
      publish_post(title: 'A story', slug: 'a-story')
      redirect = V7CMS::Redirect.create!(short_path: '/sitemap.xml', target_path: '/elsewhere')
      expect(built?('sitemap.built')).to be(false)

      redirect.update!(short_path: '/old-sitemap')
      expect(built?('sitemap.built')).to be(true)
    end

    it 'builds the sitemap again when the redirect is moved and saved again in one transaction' do
      publish_post(title: 'A story', slug: 'a-story')
      redirect = V7CMS::Redirect.create!(short_path: '/sitemap.xml', target_path: '/elsewhere')
      expect(built?('sitemap.built')).to be(false)

      V7CMS::StaticSite.deferring do
        V7CMS::Redirect.transaction do
          redirect.update!(short_path: '/old-sitemap')
          redirect.update!(target_path: '/elsewhere-too')
        end
      end

      expect(built?('sitemap.built')).to be(true)
    end

    it 'builds the sitemap again when a legacy redirect stored as /sitemap.xml/ is deleted' do
      publish_post(title: 'A story', slug: 'a-story')
      redirect = V7CMS::Redirect.create!(short_path: '/legacy-sitemap', target_path: '/elsewhere')
      redirect.update_column(:short_path, '/sitemap.xml/') # as rows saved before normalization were stored
      V7CMS::StaticSite.build_all
      expect(built?('sitemap.built')).to be(false)

      redirect.destroy!

      expect(built?('sitemap.built')).to be(true)
    end

    it 'leaves the built files alone for a redirect on an unrelated path' do
      publish_post(title: 'A story', slug: 'a-story')
      expect(V7CMS::StaticSite::ChangeMap.paths_for(V7CMS::Redirect.create!(short_path: '/old', target_path: '/new'))).to eq([])
      expect(built?('sitemap.built')).to be(true)
    end
  end
end

require_relative '../spec_helper'

RSpec.describe 'Feed Routes', type: :request do
  before do
    # Create and publish test posts
    post1 = Post.create!(
      title: 'First Post',
      slug: 'first-post',
      content: '<p>This is the first post content.</p>',
      status: 'ready'
    )
    post1.publish!

    post2 = Post.create!(
      title: 'Second Post',
      slug: 'second-post',
      content: '<p>This is the second post content.</p>',
      status: 'ready'
    )
    post2.publish!
  end

  describe 'GET /feed/rss' do
    it 'returns RSS feed with correct content type' do
      get '/feed/rss'

      expect(last_response).to be_ok
      expect(last_response.content_type).to include('application/rss+xml')
    end

    it 'generates RSS feed dynamically' do
      get '/feed/rss'

      expect(last_response.body).to include('<?xml version="1.0" encoding="UTF-8"?>')
      expect(last_response.body).to include('<rss version="2.0"')
      expect(last_response.body).to include('First Post')
      expect(last_response.body).to include('Second Post')
    end
  end

  describe 'GET /feed/atom' do
    it 'returns Atom feed with correct content type' do
      get '/feed/atom'

      expect(last_response).to be_ok
      expect(last_response.content_type).to include('application/atom+xml')
    end

    it 'generates Atom feed dynamically' do
      get '/feed/atom'

      expect(last_response.body).to include('<?xml version="1.0" encoding="UTF-8"?>')
      expect(last_response.body).to include('<feed xmlns="http://www.w3.org/2005/Atom">')
      expect(last_response.body).to include('First Post')
      expect(last_response.body).to include('Second Post')
    end
  end

  describe 'GET /sitemap.xml' do
    it 'is a plain 404 until the site URL is set' do
      get '/sitemap.xml'

      expect(last_response.status).to eq(404)
      expect(last_response.body).to include('Page Not Found')
      expect(last_response.content_type).to include('text/html')
      expect(last_response.body).not_to include('<urlset')
    end

    it 'returns the sitemap as XML once the site URL is set, whatever host the request has' do
      Setting.instance.update!(site_url: 'https://example.com')

      get '/sitemap.xml', {}, { 'HTTP_HOST' => 'other.test' }

      expect(last_response).to be_ok
      expect(last_response.content_type).to eq('application/xml;charset=utf-8')
      expect(last_response.body).to include('<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">')
      expect(last_response.body).to include('<loc>https://example.com/</loc>', '<loc>https://example.com/posts/first-post</loc>')
      expect(last_response.body).not_to include('other.test')
    end
  end

  describe 'static build requests with a blank Site URL' do
    %w[/feed/rss /feed/atom].each do |path|
      it "answers 404 for #{path}, so no file is written" do
        get path, {}, { 'v7cms.static_build' => true }

        expect(last_response.status).to eq(404)
      end

      it "still falls back to the request host for a real request to #{path}" do
        get path, {}, { 'HTTP_HOST' => 'other.test' }

        expect(last_response).to be_ok
        expect(last_response.body).to include('http://other.test')
      end
    end
  end

  describe 'a custom redirect for /sitemap.xml' do
    before { Redirect.create!(short_path: '/sitemap.xml', target_path: '/pages/map') }

    it 'wins when the site URL is set' do
      Setting.instance.update!(site_url: 'https://example.com')

      get '/sitemap.xml'

      expect(last_response.status).to eq(301)
      expect(last_response.headers['Location']).to end_with('/pages/map')
    end

    it 'wins when the site URL is blank' do
      get '/sitemap.xml'

      expect(last_response.status).to eq(301)
      expect(last_response.headers['Location']).to end_with('/pages/map')
    end
  end

  describe 'with a trailing slash' do
    it 'does not serve the feeds at /feed/rss/ or /feed/atom/' do
      %w[/feed/rss/ /feed/atom/].each do |path|
        get path

        expect(last_response.status).to eq(404), "expected #{path} to be a 404"
      end
    end
  end
end

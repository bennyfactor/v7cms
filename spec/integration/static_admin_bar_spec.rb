# frozen_string_literal: true

require 'spec_helper'

# A page view by an anonymous visitor must not call the app. The only thing a
# built page carries for admins is a loader that stays idle without the marker.
RSpec.describe 'Admin bar loader and record identity', type: :request do
  def built(relative)
    File.read(File.join(V7CMS::StaticSite.root, relative))
  end

  def body_tag(html)
    html[/<body[^>]*>/]
  end

  def publish_post(**attrs)
    V7CMS::Post.create!({ title: 'Hello', slug: 'hello', content: '<p>Body</p>' }.merge(attrs)).tap(&:publish!)
  end

  def publish_page(**attrs)
    V7CMS::Page.create!({ title: 'About', slug: 'about', content: '<p>Body</p>' }.merge(attrs)).tap(&:publish!)
  end

  let(:layout_source) { File.read(File.expand_path('../../lib/v7cms/views/layout.erb', __dir__)) }

  it 'no longer has the inline auth check in the layout' do
    expect(layout_source).not_to include('auth/me', 'Auth-based UI injection')
  end

  it 'loads admin-bar.js only after the load event and only when the marker cookie exists' do
    post_record = publish_post
    html = built('posts/hello/index.html')

    expect(post_record).to be_persisted
    expect(html).not_to include('auth/me')
    expect(html).not_to include('<script src="/js/admin-bar.js')
    expect(html).to include("addEventListener('load'", 'v7cms_admin=1', "/js/admin-bar.js?v=#{V7CMS::VERSION}")
  end

  it 'puts the same loader in the dynamic response' do
    publish_post
    get '/posts/hello'

    expect(last_response.body).not_to include('auth/me')
    expect(last_response.body).to include("addEventListener('load'", "/js/admin-bar.js?v=#{V7CMS::VERSION}")
  end

  it 'says which post an admin preview of an unpublished post is' do
    draft = V7CMS::Post.create!(title: 'Draft', slug: 'draft', content: '<p>Body</p>')
    user = V7CMS::User.create!(email: 'test@example.com', name: 'Test', provider: 'google_oauth2', uid: '12345', admin: true)
    env 'rack.session', { user_id: user.id }

    get '/posts/draft'

    expect(last_response.status).to eq(200)
    expect(body_tag(last_response.body)).to include('data-v7cms-type="post"', %(data-v7cms-id="#{draft.id}"))
  end

  it 'keeps the marker when the login check does not succeed' do
    source = File.read(File.expand_path('../../lib/v7cms/public/js/admin-bar.js', __dir__))

    expect(source.index('if (!response.ok) return;')).to be < source.index('clearMarker();')
  end

  it 'says which post a built post page is' do
    post_record = publish_post

    expect(body_tag(built('posts/hello/index.html'))).to include('data-v7cms-type="post"', %(data-v7cms-id="#{post_record.id}"))
  end

  it 'says which page a built page is' do
    page = publish_page

    expect(body_tag(built('pages/about/index.html'))).to include('data-v7cms-type="page"', %(data-v7cms-id="#{page.id}"))
  end

  it 'says which page a layout-template page is' do
    page = publish_page(slug: 'blog', title: 'Blog', page_type: 'blog_list')

    expect(body_tag(built('pages/blog/index.html'))).to include('data-v7cms-type="page"', %(data-v7cms-id="#{page.id}"))
  end

  it 'leaves the home page and the 404 page without the attributes' do
    publish_post

    expect(body_tag(built('index.html'))).not_to include('data-v7cms')
    get '/no-such-thing'
    expect(body_tag(last_response.body)).not_to include('data-v7cms')
  end

  it 'keeps a built post identical to the dynamic response' do
    publish_post
    get '/posts/hello'

    expect(last_response.body).to eq(built('posts/hello/index.html'))
  end

  it 'has no admin-bar script tag in a page with the bar script absent for anonymous visitors' do
    publish_page
    get '/pages/about'

    expect(last_response.body).not_to match(%r{<script[^>]+src="/js/admin-bar\.js})
  end

  describe 'the assets task' do
    it 'ships admin-bar.js in the gem js folder it links file by file' do
      expect(File.exist?(File.expand_path('../../lib/v7cms/public/js/admin-bar.js', __dir__))).to be true
    end
  end
end

# frozen_string_literal: true

require 'spec_helper'

# A page whose address starts with /api cannot be served at its vanity address:
# every path under /api needs a login. It is linked and served under /pages/,
# and an old link to its vanity address is redirected there.
RSpec.describe 'Pages whose address starts with /api', type: :request do
  let(:admin_user) { V7CMS::User.create!(email: 'admin@example.com', name: 'Admin', provider: 'google_oauth2', uid: '123', admin: true) }

  let!(:api_page) { create_unchecked('api', title: 'Api home').tap(&:publish!) }
  let!(:guide) { create_unchecked('guide', parent: api_page, title: 'Guide').tap(&:publish!) }

  def app
    CMS
  end

  # Bypasses the validation, as old data did.
  def create_unchecked(slug, parent: nil, title: nil)
    page = V7CMS::Page.new(title: title || slug.capitalize, slug: slug, parent: parent, content: "<p>#{slug} body</p>")
    page.save!(validate: false)
    page
  end

  before { env 'rack.session', {} }

  describe 'links' do
    it 'points a menu item at /pages/api/guide' do
      menu = V7CMS::Menu.create!(name: 'Main')
      item = V7CMS::MenuItem.create!(menu: menu, label: 'Guide', link_type: 'page', linkable: guide)
      expect(item.href).to eq('/pages/api/guide')
    end

    it 'leaves a menu item for another page at its vanity address' do
      about = V7CMS::Page.create!(title: 'About', slug: 'about')
      menu = V7CMS::Menu.create!(name: 'Main')
      item = V7CMS::MenuItem.create!(menu: menu, label: 'About', link_type: 'page', linkable: about)
      expect(item.href).to eq('/about')
    end

    it 'links the breadcrumb and the back link of the guide page under /pages' do
      get '/pages/api/guide'
      expect(last_response).to be_ok
      expect(last_response.body).to include('href="/pages/api"')
      expect(last_response.body).not_to include('href="/api"')
    end

    it 'links the subpage list of the api page under /pages' do
      get '/pages/api'
      expect(last_response).to be_ok
      expect(last_response.body).to include('href="/pages/api/guide"')
      expect(last_response.body).not_to include('href="/api/guide"')
    end

    it 'keeps vanity links for ordinary pages and escapes them' do
      parent = V7CMS::Page.create!(title: 'Docs', slug: 'docs').tap(&:publish!)
      V7CMS::Page.create!(title: 'Intro', slug: 'intro', parent: parent).tap(&:publish!)
      get '/pages/docs'
      expect(last_response.body).to include('href="/docs/intro"')
      get '/pages/docs/intro'
      expect(last_response.body).to include('href="/docs"')
    end
  end

  describe 'an old link to the vanity address' do
    def expect_permanent_redirect_to(location)
      expect(last_response.status).to eq(301)
      expect(last_response.headers['Location']).to eq(location)
      expect(last_response.headers['Cache-Control']).to eq('no-store')
    end

    it 'redirects an anonymous GET to /pages/api/guide' do
      get '/api/guide'
      expect_permanent_redirect_to('http://example.org/pages/api/guide')
    end

    it 'redirects an anonymous HEAD' do
      head '/api/guide'
      expect_permanent_redirect_to('http://example.org/pages/api/guide')
    end

    it 'does not redirect /api itself, which is an API route' do
      get '/api', {}, { 'HTTP_ACCEPT' => 'application/json' }
      expect(last_response.status).to eq(401)
    end

    it 'redirects the percent-encoded spelling' do
      get '/%61pi/guide'
      expect_permanent_redirect_to('http://example.org/pages/api/guide')
    end

    it 'redirects with a trailing slash' do
      get '/api/guide/'
      expect_permanent_redirect_to('http://example.org/pages/api/guide')
    end

    it 'leaves the query string off the redirect' do
      get '/api/guide?utm_source=mail&x=1'
      expect_permanent_redirect_to('http://example.org/pages/api/guide')
    end

    it 'builds the Location under FastCGI the way the other redirects do' do
      # Sinatra adds the script name only with prefixed_redirects, which the app
      # leaves off, so /pages/<slug> -> /pages/<full path> answers without it.
      env 'SCRIPT_NAME', '/index.fcgi'
      get '/pages/guide'
      other_redirect = last_response.headers['Location']
      expect(other_redirect).to eq('http://example.org/pages/api/guide')
      get '/api/guide'
      expect_permanent_redirect_to(other_redirect)
    end

    it 'answers 401 for an unpublished page' do
      create_unchecked('draft', parent: api_page)
      get '/api/draft', {}, { 'HTTP_ACCEPT' => 'application/json' }
      expect(last_response.status).to eq(401)
    end

    it 'answers 401 once the page is unpublished' do
      guide.unpublish!
      get '/api/guide', {}, { 'HTTP_ACCEPT' => 'application/json' }
      expect(last_response.status).to eq(401)
    end

    it 'answers 401 for a path that matches an API route even if a published page has it' do
      create_unchecked('settings', parent: api_page).tap(&:publish!)
      expect(V7CMS::Page.published.pluck(:full_slug_path)).to include('api/settings')
      get '/api/settings', {}, { 'HTTP_ACCEPT' => 'application/json' }
      expect(last_response.status).to eq(401)
      expect(last_response.headers['Cache-Control']).to eq('no-store')
      get '/%61pi/settings', {}, { 'HTTP_ACCEPT' => 'application/json' }
      expect(last_response.status).to eq(401)
    end

    # The page lookup is a courtesy. If the database fails during it, the
    # request must still get the 401 it would have got, not a 500.
    it 'answers 401, and says why on stderr, when the page lookup fails' do
      allow(V7CMS::Page).to receive(:published).and_raise(ActiveRecord::StatementInvalid, 'database is locked')

      expect { get '/api/guide' }.to output(/page lookup.*database is locked/).to_stderr
      expect(last_response.status).to eq(401)
      expect(last_response.headers['Location']).to be_nil
    end

    it 'answers 401 to a POST' do
      post '/api/guide'
      expect(last_response.status).to eq(401)
    end

    it 'answers 401 for an unknown path that is no page' do
      get '/api/nothing-here', {}, { 'HTTP_ACCEPT' => 'application/json' }
      expect(last_response.status).to eq(401)
    end

    it 'answers a logged-in admin as before: the page itself, no redirect' do
      env 'rack.session', { user_id: admin_user.id }
      get '/api/guide'
      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('guide body')
    end

    it 'computes the list of API routes once' do
      klass = CMS
      first = klass.api_route_matchers
      expect(klass.api_route_matchers).to equal(first)
      expect(first).not_to be_empty
    end
  end

  describe 'creating a page through the admin API' do
    before { env 'rack.session', { user_id: admin_user.id } }

    def post_page(attrs)
      post '/api/pages', attrs.to_json, { 'CONTENT_TYPE' => 'application/json', 'HTTP_X_REQUESTED_WITH' => 'XMLHttpRequest' }
    end

    it 'answers 422 with the message for a top-level api page' do
      post_page(title: 'Api again', slug: 'api')
      expect(last_response.status).to eq(422)
      expect(JSON.parse(last_response.body)['errors'].join).to include('reserved')
    end

    it 'answers 422 when a page is renamed to api' do
      page = V7CMS::Page.create!(title: 'Docs', slug: 'docs')
      put "/api/pages/#{page.id}", { slug: 'api' }.to_json,
          { 'CONTENT_TYPE' => 'application/json', 'HTTP_X_REQUESTED_WITH' => 'XMLHttpRequest' }
      expect(last_response.status).to eq(422)
      expect(JSON.parse(last_response.body)['errors'].join).to include('reserved')
    end
  end
end

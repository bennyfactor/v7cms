# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'API routes require a login by default', type: :request do
  let(:admin_user) { V7CMS::User.create!(email: 'admin@example.com', name: 'Admin', provider: 'google_oauth2', uid: '123', admin: true) }
  let(:plain_user) { V7CMS::User.create!(email: 'user@example.com', name: 'User', provider: 'google_oauth2', uid: '456', admin: false) }
  let(:published_post) do
    V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: '<p>x</p>').tap(&:publish!)
  end

  def app
    CMS
  end

  def login_as(user)
    env 'rack.session', { user_id: user.id }
  end

  def verbs
    V7CMS::Application.routes.except('HEAD')
  end

  def api_routes
    verbs.flat_map do |verb, routes|
      routes.filter_map do |pattern, *|
        path = pattern.to_s
        [verb, path] if path == '/api' || path.start_with?('/api/')
      end
    end.uniq
  end

  def concrete(path)
    path.gsub(/:\w+/, '1').tr('*', 'x')
  end

  def public_api?(verb, path)
    V7CMS::Application.public_api_route?(verb, path)
  end

  describe 'the public list' do
    it 'is a frozen list with a reason for every entry' do
      list = V7CMS::Application::PUBLIC_API_ROUTES
      expect(list).to be_frozen
      list.each do |entry|
        expect(entry[:why].to_s).not_to be_empty
        expect(entry[:verb]).to match(/\A[A-Z]+\z/)
        expect(entry[:path]).to start_with('/api/')
      end
    end

    it 'names exactly the routes that need no login' do
      listed = V7CMS::Application::PUBLIC_API_ROUTES.map { |e| "#{e[:verb]} #{e[:path]}" }
      expect(listed).to contain_exactly(
        'GET /api/auth/me', 'GET /api/auth/csrf', 'POST /api/auth/logout',
        'GET /api/posts/:id/comments', 'POST /api/posts/:id/comments'
      )
    end

    it 'has no entry that matches no route' do
      defined = api_routes.map { |verb, path| "#{verb} #{path}" }
      V7CMS::Application::PUBLIC_API_ROUTES.each do |entry|
        expect(defined).to include("#{entry[:verb]} #{entry[:path]}")
      end
    end
  end

  describe 'every route under /api/' do
    it 'is public by the list, or answers 401 without a session' do
      expect(api_routes.length).to be > 50
      offenders = api_routes.filter_map do |verb, path|
        next if public_api?(verb, path)

        env 'rack.session', {}
        send(verb.downcase, concrete(path), {}, { 'HTTP_ACCEPT' => 'application/json' })
        "#{verb} #{path} answered #{last_response.status}" unless last_response.status == 401
      end
      expect(offenders).to be_empty, "Unprotected API routes:\n  #{offenders.join("\n  ")}"
    end

    it 'answers 401 to a signed-in user who is not an admin' do
      login_as(plain_user)
      get '/api/assets'
      expect(last_response.status).to eq(401)
    end
  end

  describe 'routes that used to answer without a login' do
    [
      '/api/assets', '/api/assets/1', '/api/posts', '/api/posts/1', '/api/pages', '/api/pages/1',
      '/api/settings', '/api/theme', '/api/theme/preview', '/api/tags', '/api/comments/pending_count',
      '/api/version', '/api/docs', '/api/spec',
    ].each do |path|
      it "answers 401 for #{path} without a session, JSON body unchanged" do
        env 'rack.session', {}
        get path, {}, { 'HTTP_ACCEPT' => 'application/json' }
        expect(last_response.status).to eq(401)
        expect(JSON.parse(last_response.body)).to eq('error' => 'Unauthorized')
      end

      it "does not answer 401 for #{path} with an admin session" do
        login_as(admin_user)
        get path
        expect(last_response.status).not_to eq(401)
      end
    end

    it 'still lists assets, posts and settings for an admin' do
      login_as(admin_user)
      %w[/api/assets /api/posts /api/pages /api/settings /api/tags /api/version].each do |path|
        get path
        expect(last_response).to be_ok, path
      end
    end
  end

  describe 'public routes' do
    it 'answers /api/auth/me without a session' do
      env 'rack.session', {}
      get '/api/auth/me'
      expect(last_response).to be_ok
      expect(JSON.parse(last_response.body)).to eq('logged_in' => false)
    end

    it 'answers /api/auth/csrf without a session' do
      env 'rack.session', {}
      get '/api/auth/csrf'
      expect(last_response).to be_ok
      expect(JSON.parse(last_response.body)['token']).not_to be_empty
    end

    it 'answers POST /api/auth/logout without a session' do
      env 'rack.session', {}
      post '/api/auth/logout'
      expect(last_response).to be_ok
    end

    it 'lists comments of a published post without a session, the way comments.js asks' do
      env 'rack.session', {}
      get "/api/posts/#{published_post.id}/comments?limit=10&offset=0"
      expect(last_response).to be_ok
      expect(JSON.parse(last_response.body)).to include('comments')
    end

    it 'accepts a comment on a published post without a session, the way comments.js posts' do
      env 'rack.session', {}
      post "/api/posts/#{published_post.id}/comments",
           { author_name: 'A', content: 'Nice' }.to_json, { 'CONTENT_TYPE' => 'application/json' }
      expect(last_response.status).not_to eq(401)
    end
  end

  describe 'an unknown path under /api/' do
    it 'answers 401 without a session, not 404' do
      env 'rack.session', {}
      get '/api/no-such-route', {}, { 'HTTP_ACCEPT' => 'application/json' }
      expect(last_response.status).to eq(401)
      expect(JSON.parse(last_response.body)).to eq('error' => 'Unauthorized')
    end

    it 'answers 401 without a session for a deep path and for any verb' do
      env 'rack.session', {}
      delete '/api/no/such/route/at/all'
      expect(last_response.status).to eq(401)
      post '/api/also-missing'
      expect(last_response.status).to eq(401)
    end

    it 'answers 404 JSON with a session' do
      login_as(admin_user)
      get '/api/no-such-route'
      expect(last_response.status).to eq(404)
      expect(JSON.parse(last_response.body)).to eq('error' => 'Not found')
    end
  end

  it 'leaves non-API paths alone' do
    env 'rack.session', {}
    get '/admin/'
    expect(last_response.status).to eq(200)
    get '/api-docs.html'
    expect(last_response.status).to eq(401)
  end
end

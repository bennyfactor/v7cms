# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Cache-Control on API responses', type: :request do
  let(:admin_user) { V7CMS::User.create!(email: 'admin@example.com', name: 'Admin', provider: 'google_oauth2', uid: '123', admin: true) }

  def app
    CMS
  end

  def cache_header
    last_response.headers.find { |key, _| key.casecmp?('Cache-Control') }&.last
  end

  context 'with an admin login' do
    before { env 'rack.session', { user_id: admin_user.id } }

    ['/api/settings', '/api/assets', '/api/posts', '/api/tags'].each do |path|
      it "sends no-store on GET #{path}" do
        get path

        expect(last_response.status).to eq(200)
        expect(cache_header).to eq('no-store')
      end
    end

    it 'sends no-store on a write route' do
      post '/api/tags', { name: 'ruby' }.to_json, 'CONTENT_TYPE' => 'application/json'

      expect(last_response.status).to eq(201)
      expect(cache_header).to eq('no-store')
    end

    it 'sends no-store on a 404 JSON for an unknown path' do
      get '/api/nothing-here'

      expect(last_response.status).to eq(404)
      expect(cache_header).to eq('no-store')
    end

    it 'sends no-store on a 422' do
      post '/api/tags', 'not json', 'CONTENT_TYPE' => 'application/json'

      expect(last_response.status).to eq(422)
      expect(cache_header).to eq('no-store')
    end

    it 'sends no-store even when the route sets a cacheable header itself' do
      # rubocop:disable RSpec/AnyInstance
      allow_any_instance_of(CMS).to receive(:json) do |instance, data|
        instance.cache_control(:public, max_age: 3600)
        instance.content_type :json
        data.to_json
      end
      # rubocop:enable RSpec/AnyInstance

      get '/api/settings'

      expect(last_response.status).to eq(200)
      expect(cache_header).to eq('no-store')
    end
  end

  context 'without a login' do
    before { env 'rack.session', {} }

    it 'sends no-store on the 401' do
      get '/api/settings'

      expect(last_response.status).to eq(401)
      expect(cache_header).to eq('no-store')
    end
  end

  context 'with the public routes' do
    before { env 'rack.session', {} }

    it 'sends no-store on GET /api/auth/me' do
      get '/api/auth/me'

      expect(cache_header).to eq('no-store')
    end

    it 'sends no-store on GET /api/auth/csrf' do
      get '/api/auth/csrf'

      expect(cache_header).to eq('no-store')
    end

    it 'leaves the header of a public route alone' do
      # rubocop:disable RSpec/AnyInstance
      allow_any_instance_of(CMS).to receive(:json) do |instance, data|
        instance.cache_control(:public, max_age: 60)
        instance.content_type :json
        data.to_json
      end
      # rubocop:enable RSpec/AnyInstance

      post '/api/auth/logout'

      expect(cache_header).to include('public')
    end
  end
end

# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

# The login filter and the router must never disagree about what is under /api.
# Sinatra lets a literal character in a route match its percent-encoded form, so
# every encoded spelling of an API path reaches the same route as the plain one.
RSpec.describe 'API paths in percent-encoded form', type: :request do
  let(:admin_user) { V7CMS::User.create!(email: 'admin@example.com', name: 'Admin', provider: 'google_oauth2', uid: '123', admin: true) }
  let(:published_post) { V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: '<p>x</p>').tap(&:publish!) }
  let(:json_accept) { { 'HTTP_ACCEPT' => 'application/json' } }

  def app
    CMS
  end

  before { env 'rack.session', {} }

  def api_routes
    V7CMS::Application.routes.except('HEAD').flat_map do |verb, routes|
      routes.filter_map do |pattern, *|
        path = pattern.to_s
        [verb, path] if path == '/api' || path.start_with?('/api/')
      end
    end.uniq
  end

  def concrete(path)
    path.gsub(/:\w+/, '1').tr('*', 'x')
  end

  def protected_routes
    api_routes.reject { |verb, path| V7CMS::Application.public_api_route?(verb, path) }
  end

  # Spellings of /api with one letter percent-encoded, plus the slash as %2F and %2f.
  def spellings(path)
    rest = path.delete_prefix('/api')
    [
      "/%61pi#{rest}", "/a%70i#{rest}", "/ap%69#{rest}",
      "/api#{rest.sub('/', '%2F')}", "/api#{rest.sub('/', '%2f')}",
    ].uniq.reject { |spelling| spelling == path }
  end

  def request_as(verb, path)
    send(verb.downcase, path, {}, json_accept)
    last_response
  end

  describe 'the cases found in review, without a session' do
    [
      '/%61pi/settings', '/a%70i/settings', '/ap%69/settings', '/%61pi/posts', '/%61pi/assets',
      '/%61pi/theme', '/%61pi/version', '/%61pi', '/%61pi%2Fsettings', '/%61pi%2fsettings',
    ].each do |path|
      it "answers 401 for #{path}" do
        response = request_as('GET', path)
        expect(response.status).to eq(401)
        expect(JSON.parse(response.body)).to eq('error' => 'Unauthorized')
      end
    end

    it 'answers 401 for an unknown encoded path' do
      expect(request_as('GET', '/%61pi/no-such-route').status).to eq(401)
      expect(request_as('DELETE', '/a%70i/no/such/route').status).to eq(401)
    end

    it 'answers 404 JSON for an unknown encoded path with an admin session' do
      env 'rack.session', { user_id: admin_user.id }
      response = request_as('GET', '/%61pi/no-such-route')
      expect(response.status).to eq(404)
      expect(JSON.parse(response.body)).to eq('error' => 'Not found')
    end

    it 'does not hand an unknown encoded API path back to Apache as an HTML 404' do
      root = Dir.mktmpdir('v7cms-encoded-api')
      allow(V7CMS).to receive(:project_root).and_return(root)
      FileUtils.mkdir_p(File.join(root, 'error'))
      File.write(File.join(root, 'error', '404.shtml'), 'not here')
      HtaccessGenerator.generate
      env 'rack.session', { user_id: admin_user.id }
      get '/%61pi/no-such-route', {}, json_accept.merge('SERVER_SOFTWARE' => 'Apache')
      expect(last_response.status).to eq(404)
      expect(last_response.headers['Location']).to be_nil
      expect(JSON.parse(last_response.body)).to eq('error' => 'Not found')
    ensure
      FileUtils.remove_entry(root) if root
    end
  end

  describe 'every protected route, spelled with part of /api percent-encoded' do
    it 'answers 401 without a session' do
      expect(protected_routes.length).to be > 45
      offenders = protected_routes.flat_map do |verb, path|
        spellings(concrete(path)).filter_map do |spelling|
          response = request_as(verb, spelling)
          "#{verb} #{spelling} answered #{response.status}" unless response.status == 401
        end
      end
      expect(offenders).to be_empty, "Reachable without a login:\n  #{offenders.join("\n  ")}"
    end
  end

  describe 'a double-encoded /api' do
    it 'answers 401 and returns no data (the filter decodes repeatedly)' do
      %w[/%2561pi/settings /%2561pi/posts /%252561pi/settings /api%252Fsettings].each do |path|
        response = request_as('GET', path)
        expect(response.status).to eq(401), path
        expect(response.body).not_to include('"settings"'), path
      end
    end
  end

  describe 'public routes in encoded form' do
    it 'serves /api/auth/me spelled /%61pi/auth/me' do
      response = request_as('GET', '/%61pi/auth/me')
      expect(response.status).to eq(200)
      expect(JSON.parse(response.body)).to eq('logged_in' => false)
    end

    it 'serves the other spellings and the other public routes' do
      expect(request_as('GET', '/ap%69/auth/csrf').status).to eq(200)
      expect(request_as('GET', '/api%2Fauth%2Fme').status).to eq(200)
      expect(request_as('POST', '/%61pi/auth/logout').status).to eq(200)
      response = request_as('GET', "/%61pi/posts/#{published_post.id}/comments")
      expect(response.status).to eq(200)
      expect(JSON.parse(response.body)).to include('comments')
    end

    # The post-details route (/api/posts/:id, protected) is defined before the
    # comments route. On its own the router's matcher reads /api/posts/1%2Fcomments
    # as that details route with an id of "1/comments". Two things keep that
    # from exposing the post, and each is pinned here.
    describe 'an encoded slash before "comments"' do
      let(:encoded_forms) do
        id = published_post.id
        ["/api/posts/#{id}%2Fcomments", "/api/posts/#{id}%2fcomments", "/%61pi/posts/#{id}%2Fcomments",
         "/api/posts%2F#{id}%2Fcomments",]
      end

      it 'is answered by the comments route, never with the post itself' do
        %w[GET HEAD].each do |verb|
          encoded_forms.each do |path|
            response = request_as(verb, path)
            expect(response.status).to eq(200), "#{verb} #{path} answered #{response.status}"
            expect(response.body).not_to include('"title"', '"content"', '"slug"'), "#{verb} #{path} returned post fields"
            expect(JSON.parse(response.body).keys).to eq(%w[comments pagination]) if verb == 'GET'
          end
        end
      end

      it 'is not on the public list in its raw form, so it would need a login if it reached the router unchanged' do
        encoded_forms.first(2).each do |path|
          expect(V7CMS::Application.public_api_route?('GET', path)).to be(false), path
          expect(V7CMS::Application.public_api_route?('HEAD', path)).to be(false), path
        end
        expect(V7CMS::Application.public_api_route?('GET', "/api/posts/#{published_post.id}/comments")).to be(true)
      end

      it 'needs a login for the post-details route however its slash is spelled' do
        id = published_post.id
        verbs = %w[GET HEAD]
        ["/api/posts/#{id}", "/api/posts%2F#{id}", "/api%2Fposts%2F#{id}", "/%61pi/posts/#{id}"].each do |path|
          verbs.each do |verb|
            response = request_as(verb, path)
            expect(response.status).to eq(401), "#{verb} #{path} answered #{response.status}"
            expect(response.body).not_to include('"title"'), "#{verb} #{path} returned the post"
          end
        end
      end
    end

    it 'does not make a protected route public with an encoded tail' do
      [
        '/api/posts/1/comments%2f..%2f..%2fsettings', '/api/posts/1/comments%2F..%2F..%2Fsettings',
        '/api/auth/me%2f..%2f..%2fsettings', '/%61pi/auth/me%2f..%2f..%2fsettings',
        '/api/auth/csrf%2f..%2fsettings', '/api/auth/me/../settings', '/api/auth/me%00',
        '/api/posts/1%2fcomments%2f..%2f..%2f..%2fsettings',
      ].each do |path|
        response = request_as('GET', path)
        expect(response.status).to eq(401), "#{path} answered #{response.status}"
        expect(response.body).not_to include('"settings"'), path
      end
    end
  end
end

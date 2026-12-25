# frozen_string_literal: true

require 'spec_helper'

# The v7cms_admin cookie only tells the page's script that a browser has probably
# logged in, so it knows to ask the app. It holds no secret and no route reads it.
RSpec.describe 'Admin marker cookie' do
  let(:user) { User.create!(email: 'test@example.com', provider: 'google', uid: '12345', name: 'Test User', admin: true) }
  let(:session_env) { { 'rack.session' => { user_id: user.id } } }

  def marker_lines
    Array(last_response.headers['Set-Cookie'] || '').join("\n").split("\n").grep(/\Av7cms_admin=/)
  end

  def cleared?(line)
    line.start_with?('v7cms_admin=;') && line.match?(/expires=Thu, 01 Jan 1970/i) && line.match?(%r{path=/(;|\z)}i)
  end

  describe 'on login' do
    before do
      OmniAuth.config.test_mode = true
      OmniAuth.config.mock_auth[:google_oauth2] = OmniAuth::AuthHash.new(
        'provider' => 'google_oauth2', 'uid' => '12345',
        'info' => { 'email' => 'test@example.com', 'name' => 'Test User' }
      )
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('ADMIN_EMAILS').and_return('test@example.com')
    end

    it 'sets a session cookie with value 1 and the exact attributes' do
      get '/auth/google_oauth2/callback'

      line = marker_lines.first
      expect(line).to start_with('v7cms_admin=1;')
      expect(line).to match(%r{path=/}i).and match(/samesite=lax/i)
      expect(line).not_to match(/httponly|expires|max-age|;\s*secure/i)
    end

    it 'adds Secure under the same condition the session cookie uses' do
      allow(CMS).to receive(:sessions).and_return(secure: true, same_site: :lax, httponly: true)

      get '/auth/google_oauth2/callback', {}, { 'HTTPS' => 'on', 'rack.url_scheme' => 'https' }

      expect(marker_lines.first).to match(/;\s*secure/i)
    end

    it 'does not set it when the login is refused' do
      allow(ENV).to receive(:[]).with('ADMIN_EMAILS').and_return('someone@else.com')

      get '/auth/google_oauth2/callback'

      expect(last_response.status).to eq(403)
      expect(marker_lines).to be_empty
    end
  end

  describe 'POST /api/auth/logout' do
    it 'clears the marker' do
      post '/api/auth/logout', {}, session_env

      expect(marker_lines.size).to eq(1)
      expect(cleared?(marker_lines.first)).to be true
    end
  end

  describe 'GET /api/auth/me' do
    it 'sets a missing marker for a logged-in user' do
      get '/api/auth/me', {}, session_env

      expect(marker_lines.first).to start_with('v7cms_admin=1;')
    end

    it 'clears a stale marker when nobody is logged in' do
      get '/api/auth/me', {}, { 'HTTP_COOKIE' => 'v7cms_admin=1' }

      expect(JSON.parse(last_response.body)['logged_in']).to be false
      expect(cleared?(marker_lines.first)).to be true
      expect(marker_lines.first).to match(%r{path=/(;|\z)}i)
    end

    it 'is never cached' do
      get '/api/auth/me', {}, session_env

      expect(last_response.headers['Cache-Control']).to eq('no-store')
    end
  end

  describe 'a request carrying the marker without a session' do
    it 'gets no extra access' do
      get '/api/users', {}, { 'HTTP_COOKIE' => 'v7cms_admin=1' }

      expect(last_response.status).to eq(401)
    end
  end
end

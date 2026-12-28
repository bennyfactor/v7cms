require 'spec_helper'

RSpec.describe 'Settings Routes' do
  let(:user) { User.create!(email: 'admin@example.com', provider: 'google_oauth2', uid: '12345', name: 'Admin', admin: true) }

  # Every API route needs a login by default; examples about the logged-out
  # answer say so with `without_login`.
  before { env 'rack.session', { user_id: user.id } }

  def without_login
    env 'rack.session', {}
  end

  describe 'GET /api/settings' do
    it 'returns current settings' do
      get '/api/settings'

      expect(last_response).to be_ok
      data = JSON.parse(last_response.body)
      expect(data['settings']).to be_present
      expect(data['settings']['site_title']).to eq('v7cms')
    end

    it 'answers 401 for /api/settings without a login' do
      without_login
      get '/api/settings'

      expect(last_response.status).to eq(401)
    end

    it 'includes all settings fields' do
      get '/api/settings'

      data = JSON.parse(last_response.body)
      settings = data['settings']

      expect(settings).to have_key('site_title')
      expect(settings).to have_key('site_tagline')
      expect(settings).to have_key('site_author')
      expect(settings).to have_key('welcome_title')
      expect(settings).to have_key('welcome_subtitle')
      expect(settings).to have_key('footer_text')
      expect(settings).to have_key('show_copyright_year')
      expect(settings).to have_key('meta_description')
      expect(settings).to have_key('meta_keywords')
      expect(settings).to have_key('contact_email')
      expect(settings).to have_key('github_url')
      expect(settings).to have_key('social_url')
      expect(settings).to have_key('posts_per_page')
      expect(settings).to have_key('date_format')
    end

    it 'includes allow_comments in response' do
      Setting.instance.update!(allow_comments: false)
      get '/api/settings'
      json = JSON.parse(last_response.body)
      expect(json['settings']['allow_comments']).to eq(false)
    end

    it 'includes reserved_redirect_paths in response' do
      Setting.instance.update!(reserved_redirect_paths: '/admin,/api,/custom')
      get '/api/settings'
      json = JSON.parse(last_response.body)
      expect(json['settings']['reserved_redirect_paths']).to eq('/admin,/api,/custom')
    end
  end

  describe 'PUT /api/settings' do
    context 'when not logged in' do
      it 'returns 401 unauthorized' do
        without_login
        put '/api/settings',
          { site_title: 'New Title' }.to_json,
          { 'CONTENT_TYPE' => 'application/json' }

        expect(last_response.status).to eq(401)
      end
    end

    context 'when logged in' do
      it 'updates settings' do
        put '/api/settings',
          { site_title: 'My Custom CMS', footer_text: 'Custom Footer' }.to_json,
          { 'rack.session' => { user_id: user.id }, 'CONTENT_TYPE' => 'application/json' }

        expect(last_response).to be_ok
        data = JSON.parse(last_response.body)
        expect(data['settings']['site_title']).to eq('My Custom CMS')
        expect(data['settings']['footer_text']).to eq('Custom Footer')

        # Verify database was updated
        settings = Setting.instance.reload
        expect(settings.site_title).to eq('My Custom CMS')
        expect(settings.footer_text).to eq('Custom Footer')
      end

      it 'saves and returns the site URL, normalized' do
        put '/api/settings',
          { site_url: 'https://example.com/' }.to_json,
          { 'rack.session' => { user_id: user.id }, 'CONTENT_TYPE' => 'application/json' }

        expect(last_response).to be_ok
        expect(JSON.parse(last_response.body)['settings']['site_url']).to eq('https://example.com')
        expect(Setting.instance.reload.site_url).to eq('https://example.com')

        get '/api/settings'
        expect(JSON.parse(last_response.body)['settings']['site_url']).to eq('https://example.com')
      end

      it 'rejects a site URL with a path' do
        put '/api/settings',
          { site_url: 'https://example.com/blog' }.to_json,
          { 'rack.session' => { user_id: user.id }, 'CONTENT_TYPE' => 'application/json' }

        expect(last_response.status).to eq(422)
      end

      it 'returns validation errors for invalid data' do
        put '/api/settings',
          { site_title: '' }.to_json,
          { 'rack.session' => { user_id: user.id }, 'CONTENT_TYPE' => 'application/json' }

        expect(last_response.status).to eq(422)
        data = JSON.parse(last_response.body)
        expect(data['errors']).to be_present
      end

      it 'returns 422 for malformed JSON' do
        put '/api/settings',
          'invalid json content',
          { 'rack.session' => { user_id: user.id }, 'CONTENT_TYPE' => 'application/json' }

        expect(last_response.status).to eq(422)
        data = JSON.parse(last_response.body)
        expect(data['errors']).to include('Invalid JSON')
      end

      it 'validates email format' do
        put '/api/settings',
          { contact_email: 'invalid-email' }.to_json,
          { 'rack.session' => { user_id: user.id }, 'CONTENT_TYPE' => 'application/json' }

        expect(last_response.status).to eq(422)
        data = JSON.parse(last_response.body)
        expect(data['errors']).to be_present
      end

      it 'validates URL format' do
        put '/api/settings',
          { github_url: 'not a url' }.to_json,
          { 'rack.session' => { user_id: user.id }, 'CONTENT_TYPE' => 'application/json' }

        expect(last_response.status).to eq(422)
        data = JSON.parse(last_response.body)
        expect(data['errors']).to be_present
      end

      it 'updates multiple fields at once' do
        put '/api/settings',
          {
            site_title: 'My Blog',
            welcome_title: 'Welcome to My Blog',
            footer_text: 'Copyright My Blog',
            posts_per_page: 20
          }.to_json,
          { 'rack.session' => { user_id: user.id }, 'CONTENT_TYPE' => 'application/json' }

        expect(last_response).to be_ok
        data = JSON.parse(last_response.body)
        expect(data['settings']['site_title']).to eq('My Blog')
        expect(data['settings']['welcome_title']).to eq('Welcome to My Blog')
        expect(data['settings']['footer_text']).to eq('Copyright My Blog')
        expect(data['settings']['posts_per_page']).to eq(20)
      end

      it 'updates allow_comments' do
        put '/api/settings', {
          allow_comments: false
        }.to_json, { 'rack.session' => { user_id: user.id }, 'CONTENT_TYPE' => 'application/json' }

        expect(last_response.status).to eq(200)
        expect(Setting.instance.allow_comments).to eq(false)
      end

      it 'updates reserved_redirect_paths' do
        put '/api/settings', {
          reserved_redirect_paths: '/admin,/api,/custom,/imgs'
        }.to_json, { 'rack.session' => { user_id: user.id }, 'CONTENT_TYPE' => 'application/json' }

        expect(last_response.status).to eq(200)
        data = JSON.parse(last_response.body)
        expect(data['settings']['reserved_redirect_paths']).to eq('/admin,/api,/custom,/imgs')
        expect(Setting.instance.reload.reserved_redirect_paths).to eq('/admin,/api,/custom,/imgs')
      end
    end
  end

  describe 'GET /api/settings/post-layouts' do
    it 'returns available post layouts' do
      get '/api/settings/post-layouts'

      expect(last_response).to be_ok
      data = JSON.parse(last_response.body)
      expect(data['layouts']).to be_an(Array)
      expect(data['layouts'].length).to be >= 2
    end

    it 'includes all built-in layouts' do
      get '/api/settings/post-layouts'

      data = JSON.parse(last_response.body)
      layout_names = data['layouts'].map { |l| l['name'] }
      expect(layout_names).to include('standard', 'minimal')
    end

    it 'marks built-in layouts correctly' do
      get '/api/settings/post-layouts'

      data = JSON.parse(last_response.body)
      standard = data['layouts'].find { |l| l['name'] == 'standard' }
      expect(standard['builtin']).to be true
    end

    it 'includes formatted labels' do
      get '/api/settings/post-layouts'

      data = JSON.parse(last_response.body)
      minimal = data['layouts'].find { |l| l['name'] == 'minimal' }
      expect(minimal['label']).to eq('Minimal')
    end

    it 'answers 401 for /api/settings/post-layouts without a login' do
      without_login
      get '/api/settings/post-layouts'

      expect(last_response.status).to eq(401)
    end
  end

  describe 'layout_post setting' do
    it 'returns layout_post in GET /api/settings' do
      get '/api/settings'

      data = JSON.parse(last_response.body)
      expect(data['settings']).to have_key('layout_post')
    end

    it 'defaults to standard' do
      get '/api/settings'

      data = JSON.parse(last_response.body)
      expect(data['settings']['layout_post']).to eq('standard')
    end

    context 'when logged in' do
      it 'updates layout_post setting' do
        put '/api/settings',
          { layout_post: 'minimal' }.to_json,
          { 'rack.session' => { user_id: user.id }, 'CONTENT_TYPE' => 'application/json' }

        expect(last_response).to be_ok
        data = JSON.parse(last_response.body)
        expect(data['settings']['layout_post']).to eq('minimal')
      end

      it 'rejects invalid layout_post values' do
        put '/api/settings',
          { layout_post: 'invalid_layout' }.to_json,
          { 'rack.session' => { user_id: user.id }, 'CONTENT_TYPE' => 'application/json' }

        expect(last_response.status).to eq(422)
        data = JSON.parse(last_response.body)
        expect(data['errors']).to be_present
      end

      it 'resets layout_post to default on reset' do
        Setting.instance.update!(layout_post: 'minimal')

        post '/api/settings/reset',
          {},
          { 'rack.session' => { user_id: user.id }, 'CONTENT_TYPE' => 'application/json' }

        expect(last_response).to be_ok
        data = JSON.parse(last_response.body)
        expect(data['settings']['layout_post']).to eq('standard')
      end
    end
  end

  describe 'POST /api/settings/reset' do
    context 'when not logged in' do
      it 'returns 401 unauthorized' do
        without_login
        post '/api/settings/reset', {}, { 'CONTENT_TYPE' => 'application/json' }

        expect(last_response.status).to eq(401)
      end
    end

    context 'when logged in' do
      it 'resets settings to defaults' do
        # First, modify settings
        settings = Setting.instance
        settings.update!(
          site_title: 'Custom Title',
          welcome_title: 'Custom Welcome',
          posts_per_page: 50
        )

        # Reset to defaults
        post '/api/settings/reset',
          {},
          { 'rack.session' => { user_id: user.id }, 'CONTENT_TYPE' => 'application/json' }

        expect(last_response).to be_ok
        data = JSON.parse(last_response.body)
        expect(data['settings']['site_title']).to eq('v7cms')
        expect(data['settings']['welcome_title']).to eq('Welcome to v7cms')
        expect(data['settings']['posts_per_page']).to eq(10)

        # Verify database was updated
        settings.reload
        expect(settings.site_title).to eq('v7cms')
        expect(settings.welcome_title).to eq('Welcome to v7cms')
        expect(settings.posts_per_page).to eq(10)
      end
    end
  end
end

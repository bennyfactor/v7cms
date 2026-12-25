# frozen_string_literal: true

require_relative '../spec_helper'

RSpec.describe 'Forms embedded in pages and posts', type: :request do
  let(:forms_script) { "<script src=\"/js/forms.js?v=#{V7CMS::VERSION}\"></script>" }

  def app
    CMS
  end

  def create_form(slug, require_recaptcha:)
    V7CMS::Form.create!(name: slug.capitalize, slug: slug, published: true, require_recaptcha: require_recaptcha)
               .tap { |f| f.form_fields.create!(field_type: 'text', name: 'name', label: 'Name', position: 0) }
  end

  def publish_page(content)
    V7CMS::Page.create!(title: 'Contact us', slug: 'contact-us', content: content).tap(&:publish!)
  end

  def publish_post(content, comments: false)
    V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: content, comments_enabled: comments).tap(&:publish!)
  end

  around do |example|
    saved = ENV.fetch('RECAPTCHA_SITE_KEY', nil)
    ENV['RECAPTCHA_SITE_KEY'] = 'site-key-1'
    example.run
  ensure
    saved ? ENV['RECAPTCHA_SITE_KEY'] = saved : ENV.delete('RECAPTCHA_SITE_KEY')
  end

  context 'with a page' do
    it 'loads the forms script, reCAPTCHA and its config for a form that requires it' do
      create_form('contact', require_recaptcha: true)
      publish_page('<p>Hi</p>[form:contact]')

      get '/pages/contact-us'

      expect(last_response.body).to include(forms_script, 'window.RECAPTCHA_SITE_KEY = "site-key-1"')
      expect(last_response.body.scan(forms_script).length).to eq(1)
    end

    it 'loads only the forms script for a form that does not require reCAPTCHA' do
      create_form('plain', require_recaptcha: false)
      publish_page('[form:plain]')

      get '/pages/contact-us'

      expect(last_response.body).to include(forms_script)
      expect(last_response.body).not_to include('recaptcha/api.js', 'window.RECAPTCHA_SITE_KEY')
    end

    it 'loads the scripts once for several forms' do
      create_form('one', require_recaptcha: true)
      create_form('two', require_recaptcha: false)
      publish_page('[form:one] [form:two]')

      get '/contact-us'

      expect(last_response.body.scan(forms_script).length).to eq(1)
      expect(last_response.body.scan('window.RECAPTCHA_SITE_KEY =').length).to eq(1)
    end

    it 'loads nothing form related without a form shortcode' do
      publish_page('<p>Just text</p>')

      get '/pages/contact-us'

      expect(last_response.body).not_to include('/js/forms.js', 'recaptcha', 'RECAPTCHA')
    end

    it 'loads nothing when the shortcode names a form that does not exist' do
      publish_page('[form:ghost]')

      get '/pages/contact-us'

      expect(last_response.body).not_to include('/js/forms.js')
    end

    it 'puts the scripts in the built static file too' do
      create_form('contact', require_recaptcha: true)
      publish_page('[form:contact]')

      built = File.read(File.join(V7CMS::StaticSite.root, 'pages/contact-us/index.html'))

      expect(built).to include(forms_script, 'window.RECAPTCHA_SITE_KEY = "site-key-1"')
      expect(built).not_to include('google.com/recaptcha')
    end

    it 'loads only the forms script in the built file when the site key is blank' do
      ENV['RECAPTCHA_SITE_KEY'] = ' '
      create_form('contact', require_recaptcha: true)
      publish_page('[form:contact]')

      built = File.read(File.join(V7CMS::StaticSite.root, 'pages/contact-us/index.html'))

      expect(built).to include(forms_script)
      expect(built).not_to include('google.com/recaptcha', 'RECAPTCHA_SITE_KEY')
    end

    it 'carries the key but no Google script in the built file when the site key is set' do
      ENV['RECAPTCHA_SITE_KEY'] = 'abc'
      create_form('contact', require_recaptcha: true)
      publish_page('[form:contact]')

      built = File.read(File.join(V7CMS::StaticSite.root, 'pages/contact-us/index.html'))

      expect(built).to include(forms_script, 'window.RECAPTCHA_SITE_KEY = "abc"')
      expect(built).not_to include('google.com/recaptcha')
    end

    it 'escapes the site key in the built file script URL and JavaScript' do
      ENV['RECAPTCHA_SITE_KEY'] = 'a"b</script>&c'
      create_form('contact', require_recaptcha: true)
      publish_page('[form:contact]')

      built = File.read(File.join(V7CMS::StaticSite.root, 'pages/contact-us/index.html'))

      expect(built).to include('window.RECAPTCHA_SITE_KEY = "a\\"b\\u003c/script\\u003e\\u0026c";')
      expect(built).not_to include('</script>&c')
    end
  end

  context 'with a post' do
    it 'loads the forms script, reCAPTCHA and its config for a form that requires it' do
      create_form('contact', require_recaptcha: true)
      publish_post('[form:contact]')

      get '/posts/hello'

      expect(last_response.body).to include(forms_script, 'window.RECAPTCHA_SITE_KEY = "site-key-1"')
    end

    it 'loads only the forms script for a form that does not require reCAPTCHA' do
      create_form('plain', require_recaptcha: false)
      publish_post('[form:plain]')

      get '/posts/hello'

      expect(last_response.body).to include(forms_script)
      expect(last_response.body).not_to include('recaptcha/api.js', 'window.RECAPTCHA_SITE_KEY')
    end

    it 'loads nothing form related without a form shortcode' do
      publish_post('<p>Just text</p>')

      get '/posts/hello'

      expect(last_response.body).not_to include('/js/forms.js')
    end

    it 'carries both configurations and no Google script when comments are on too' do
      V7CMS::Setting.instance.update!(allow_comments: true)
      create_form('contact', require_recaptcha: true)
      publish_post('[form:contact]', comments: true)

      get '/posts/hello'

      body = last_response.body
      expect(body).not_to include('google.com/recaptcha')
      expect(body).to include('const RECAPTCHA_SITE_KEY = "site-key-1"', 'window.RECAPTCHA_SITE_KEY = "site-key-1"')
      expect(body).to include('/js/comments.js', forms_script)
    end

    it 'loads the scripts in the minimal post layout' do
      V7CMS::Setting.instance.update!(layout_post: 'minimal')
      create_form('contact', require_recaptcha: true)
      publish_post('[form:contact]')

      get '/posts/hello'

      expect(last_response.body).to include(forms_script, 'window.RECAPTCHA_SITE_KEY = "site-key-1"')
      expect(last_response.body).not_to include('google.com/recaptcha')
    end
  end

  describe 'the versioned script URL' do
    it 'is served by the comments script route, which ignores the query string' do
      get "/js/comments.js?v=#{V7CMS::VERSION}"

      expect(last_response.status).to eq(200)
      expect(last_response.body).to eq(File.read(File.join(V7CMS.gem_root, 'lib', 'v7cms', 'public', 'js', 'comments.js')))
    end
  end

  describe 'the standalone form page' do
    it 'still loads the script and reCAPTCHA once' do
      create_form('contact', require_recaptcha: true)

      get '/forms/contact'

      expect(last_response.body.scan(forms_script).length).to eq(1)
      expect(last_response.body).to include('window.RECAPTCHA_SITE_KEY = "site-key-1"')
      expect(last_response.body).not_to include('google.com/recaptcha')
    end
  end
end

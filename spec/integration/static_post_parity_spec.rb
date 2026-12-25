# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Static post comments parity', type: :request do
  # Tripwire, not a behaviour test: there is no JavaScript runner in this repo,
  # so these only guard against the script drifting from the API's response shape.
  describe 'comments.js source' do
    let(:source) { File.read(File.expand_path('../../lib/v7cms/public/js/comments.js', __dir__)) }

    it 'reads the total from the pagination object the API returns' do
      expect(source).to include('pagination.total')
      expect(source).not_to include('data.total')
    end

    it 'does not ask the app whether comments are open before loading them' do
      expect(source).not_to include('fetch(`/api/posts/${postId}`)')
    end

    it 'only asks reCAPTCHA for a token when it is configured and ready to execute' do
      expect(source).to include("typeof recaptchaObj?.execute !== 'function'")
    end

    it 'tells the visitor to retry instead of sending a request the server would refuse' do
      expect(source).to include('Spam protection is still loading. Please try again in a moment.')
    end

    it 'replaces the form with the closed notice by id when comments close' do
      expect(source).to include("'comments-closed-message'")
    end

    it 'handles a 403 from the comment POST as closed comments' do
      expect(source).to include('response.status === 403', 'Comments are closed for this post.')
    end
  end

  describe 'forms.js source' do
    let(:source) { File.read(File.expand_path('../../lib/v7cms/public/js/forms.js', __dir__)) }

    it 'tells the visitor to retry instead of sending a request the server would refuse' do
      expect(source).to include('Spam protection is still loading. Please try again in a moment.')
    end
  end

  describe 'comments block in a built post' do
    let(:env_keys) { %w[RECAPTCHA_SITE_KEY RECAPTCHA_PROJECT_ID RECAPTCHA_API_KEY] }

    around do |example|
      saved = env_keys.to_h { |k| [k, ENV.fetch(k, nil)] }
      env_keys.each { |k| ENV.delete(k) }
      example.run
    ensure
      saved.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
    end

    def built(slug = 'hello')
      File.read(File.join(V7CMS::StaticSite.root, "posts/#{slug}/index.html"))
    end

    def publish_post(**attrs)
      V7CMS::Post.create!({ title: 'Hello', slug: 'hello', content: '<p>Body</p>' }.merge(attrs)).tap(&:publish!)
    end

    shared_examples 'a built post with comments' do
      it 'has the form, post id and script with the standard reCAPTCHA script when a key is set' do
        ENV['RECAPTCHA_SITE_KEY'] = 'abc'
        post_record = publish_post

        expect(built).to include(
          'id="comment-form"', 'id="comment-form-heading"', "POST_ID = #{post_record.id}", "<script src=\"/js/comments.js?v=#{V7CMS::VERSION}\"></script>",
          'RECAPTCHA_SITE_KEY = "abc"', 'RECAPTCHA_ENTERPRISE = false'
        )
        expect(built).not_to include('google.com/recaptcha')
      end

      it 'uses the enterprise script when a project and API key are set too' do
        ENV['RECAPTCHA_SITE_KEY'] = 'abc'
        ENV['RECAPTCHA_PROJECT_ID'] = 'proj'
        ENV['RECAPTCHA_API_KEY'] = 'secret'
        publish_post

        expect(built).to include('RECAPTCHA_SITE_KEY = "abc"', 'RECAPTCHA_ENTERPRISE = true')
        expect(built).not_to include('google.com/recaptcha')
      end

      it 'keeps the form but loads no reCAPTCHA without a site key' do
        ENV['RECAPTCHA_SITE_KEY'] = '  '
        post_record = publish_post

        expect(built).to include('id="comment-form"', "POST_ID = #{post_record.id}", '/js/comments.js', 'RECAPTCHA_SITE_KEY = ""')
      end

      it 'omits the Google script and the recaptcha marker without a site key' do
        publish_post

        expect(built).not_to include('google.com/recaptcha')
        expect(built).not_to include('data-recaptcha')
      end

      it 'escapes the site key in the script and the URL' do
        ENV['RECAPTCHA_SITE_KEY'] = 'a"b</script>&c'
        publish_post

        expect(built).to include('const RECAPTCHA_SITE_KEY = "a\\"b\\u003c/script\\u003e\\u0026c";')
        expect(built).not_to include('</script>&c')
      end

      it 'leaves the form out when comments are off for the post' do
        ENV['RECAPTCHA_SITE_KEY'] = 'abc'
        publish_post(comments_enabled: false)

        expect(built).not_to include('comment-form')
        expect(built).not_to include('/js/comments.js')
      end

      it 'rebuilds without the form when comments are turned off site-wide' do
        publish_post
        expect(built).to include('id="comment-form"')

        V7CMS::Setting.instance.update!(allow_comments: false)

        expect(built).not_to include('comment-form')
        expect(built).not_to include('/js/comments.js')
      end
    end

    context 'with the standard post layout' do
      before { V7CMS::Setting.instance.update!(layout_post: '') }

      it_behaves_like 'a built post with comments'
    end

    context 'with the minimal post layout' do
      before { V7CMS::Setting.instance.update!(layout_post: 'minimal') }

      it_behaves_like 'a built post with comments'
    end

    it 'does not load the reCAPTCHA API with the page, and marks the section for the script' do
      ENV['RECAPTCHA_SITE_KEY'] = 'abc'
      publish_post

      expect(built).not_to include('google.com/recaptcha')
      expect(built).to include('id="comments"')
    end
  end

  describe 'lazy loading in the scripts' do
    let(:comments) { File.read(File.expand_path('../../lib/v7cms/public/js/comments.js', __dir__)) }
    let(:forms) { File.read(File.expand_path('../../lib/v7cms/public/js/forms.js', __dir__)) }

    it 'does not fetch comments on DOMContentLoaded and waits for the section to come near the viewport' do
      expect(comments).not_to match(/DOMContentLoaded'[^}]*loadComments\(/m)
      expect(comments).to include('IntersectionObserver', "rootMargin: '300px'")
    end

    it 'builds the reCAPTCHA URL the page used to carry, in both scripts' do
      expect([comments, forms]).to all(include('https://www.google.com/recaptcha/${enterprise ? \'enterprise\' : \'api\'}.js?render=${encodeURIComponent(key)}'))
    end

    it 'gives up on a reCAPTCHA load after 10 seconds, in both scripts' do
      expect([comments, forms]).to all(include('RECAPTCHA_LOAD_TIMEOUT_MS = 10000', 'setTimeout', 'script.remove()'))
    end

    it 'treats a script that loads without the reCAPTCHA API as a failed load, in both scripts' do
      expect([comments, forms]).to all(include("else fail('reCAPTCHA loaded without its API')"))
      expect([comments, forms]).not_to include(a_string_including('else succeed()'))
    end

    it 'loads reCAPTCHA on focus, pointer or touch, and submit' do
      expect([comments, forms]).to all(include('focusin', 'pointerdown', 'touchstart'))
    end
  end
end

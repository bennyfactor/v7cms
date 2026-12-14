# frozen_string_literal: true

require 'spec_helper'

# A visitor who has only loaded pre-built static files has no session cookie.
# These examples run Rack::Protection with the production options
# (V7CMS::Application::PROTECTION_OPTIONS; the application skips its own copy
# under RACK_ENV=test) as outer middleware around the application, and send
# the requests as the site's scripts do. A 403 on the cross-origin examples
# comes from that outer middleware, not from the application: with the
# middleware removed from `app` the same requests are accepted.
#
# The examples with neither Origin nor Referer pin the current behaviour of
# rack-protection (it lets such requests through), which upstream may change.
RSpec.describe 'Submissions from visitors without a session', type: :request do
  let(:origin) { 'https://example.org' }
  let(:comment_body) do
    { author_name: 'Ada', author_email: 'ada@example.org', content: 'Nice post', recaptcha_token: 'token' }.to_json
  end
  let(:form_body) { { name: 'Ada', recaptcha_token: 'token' }.to_json }

  let(:blog_post) do
    V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: '<p>Body</p>', comments_enabled: true).tap(&:publish!)
  end

  let(:form) do
    V7CMS::Form.create!(name: 'Contact', slug: 'contact', published: true).tap do |f|
      f.form_fields.create!(field_type: 'text', name: 'name', label: 'Name', position: 0)
    end
  end

  def app
    Rack::Builder.new do
      use Rack::Protection, **V7CMS::Application::PROTECTION_OPTIONS
      run V7CMS::Application
    end
  end

  def submit(url, body, headers = {})
    clear_cookies
    post url, body, { 'CONTENT_TYPE' => 'application/json' }.merge(headers)
  end

  def comment_url
    "#{origin}/api/posts/#{blog_post.id}/comments"
  end

  def form_url
    "#{origin}/forms/#{form.slug}/submit"
  end

  def same_origin
    { 'HTTP_ORIGIN' => origin, 'HTTP_REFERER' => "#{origin}/posts/hello" }
  end

  def cross_origin
    { 'HTTP_ORIGIN' => 'https://evil.example', 'HTTP_REFERER' => 'https://evil.example/x' }
  end

  describe 'same-origin requests with no cookie' do
    it 'accepts a comment and stores it unapproved' do
      expect { submit(comment_url, comment_body, same_origin) }.to change(V7CMS::Comment, :count).by(1)

      expect(last_request.cookies).to be_empty
      expect(last_response.status).to eq(200)
      expect(JSON.parse(last_response.body)).to include('success' => true)
      expect(V7CMS::Comment.last.approved).to be(false)
    end

    it 'accepts an embedded form submission and stores it' do
      expect { submit(form_url, form_body, same_origin) }.to change(V7CMS::FormSubmission, :count).by(1)

      expect(last_request.cookies).to be_empty
      expect(last_response.status).to eq(200)
      expect(JSON.parse(last_response.body)).to include('success' => true)
    end
  end

  describe 'a second request after discarding the first response cookies' do
    it 'is still accepted' do
      submit(comment_url, comment_body, same_origin)

      expect { submit(comment_url, comment_body, same_origin) }.to change(V7CMS::Comment, :count).by(1)
      expect(last_response.status).to eq(200)
    end
  end

  describe 'loading a built post' do
    it 'lists comments with no cookie, Origin or Referer' do
      clear_cookies
      get "/api/posts/#{blog_post.id}/comments?limit=20&offset=0"

      expect(last_response.status).to eq(200)
      expect(JSON.parse(last_response.body)).to have_key('pagination')
    end
  end

  describe 'cross-origin requests with no cookie' do
    it 'rejects a comment' do
      expect { submit(comment_url, comment_body, cross_origin) }.not_to change(V7CMS::Comment, :count)

      expect(last_response.status).to eq(403)
    end

    it 'rejects an embedded form submission' do
      expect { submit(form_url, form_body, cross_origin) }.not_to change(V7CMS::FormSubmission, :count)

      expect(last_response.status).to eq(403)
    end
  end

  describe 'same-origin requests with neither Origin nor Referer' do
    it 'pins what happens to a comment' do
      expect { submit(comment_url, comment_body) }.to change(V7CMS::Comment, :count).by(1)

      expect(last_response.status).to eq(200)
    end

    it 'pins what happens to an embedded form submission' do
      expect { submit(form_url, form_body) }.to change(V7CMS::FormSubmission, :count).by(1)

      expect(last_response.status).to eq(200)
    end
  end
end

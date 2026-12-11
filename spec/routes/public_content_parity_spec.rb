# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Public content routes' do
  def publish_page(attrs = {})
    page = V7CMS::Page.create!({ title: 'About', slug: 'about', content: '<p>Published body</p>' }.merge(attrs))
    page.publish!
    page
  end

  describe 'GET /pages/:slug' do
    it 'renders the published version, not unpublished edits' do
      page = publish_page
      page.update!(title: 'Draft title', content: '<p>Draft body</p>')

      get '/pages/about'

      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('Published body')
      expect(last_response.body).not_to include('Draft body')
      expect(last_response.body).not_to include('Draft title')
    end

    it 'expands form shortcodes' do
      form = V7CMS::Form.create!(name: 'Contact', slug: 'contact', published: true)
      publish_page(content: '<p>Write to us</p>[form:contact]')

      get '/pages/about'

      expect(last_response.body).to include(%(data-form-slug="#{form.slug}"))
      expect(last_response.body).not_to include('[form:contact]')
    end
  end

  describe 'GET /:vanity' do
    it 'renders the published version, not unpublished edits' do
      page = publish_page
      page.update!(content: '<p>Draft body</p>')

      get '/about'

      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('Published body')
      expect(last_response.body).not_to include('Draft body')
    end
  end

  describe 'GET /posts/:slug' do
    it 'expands form shortcodes' do
      V7CMS::Form.create!(name: 'Contact', slug: 'contact', published: true)
      post_record = V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: '<p>Hi</p>[form:contact]')
      post_record.publish!

      get '/posts/hello'

      expect(last_response.body).to include('data-form-slug="contact"')
      expect(last_response.body).not_to include('[form:contact]')
    end
  end

  describe 'copyright year' do
    it 'is filled in by the browser so built pages do not freeze it' do
      V7CMS::Setting.instance.update!(show_copyright_year: true)
      V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x').publish!

      get '/posts/hello'

      expect(last_response.body).to include(%(<span data-current-year>#{Time.now.year}</span>))
      expect(last_response.body).to include('[data-current-year]')
    end
  end
end

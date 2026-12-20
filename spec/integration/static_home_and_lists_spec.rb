# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Static home page and list pages', type: :request do
  let(:root) { V7CMS::StaticSite.root }
  let(:ajax) { { 'CONTENT_TYPE' => 'application/json', 'HTTP_X_REQUESTED_WITH' => 'XMLHttpRequest' } }

  def app
    CMS
  end

  def file(relative)
    File.join(root, relative)
  end

  def built(relative)
    File.read(file(relative))
  end

  def built?(relative)
    File.exist?(file(relative))
  end

  def publish_post(title:, slug:)
    V7CMS::Post.create!(title: title, slug: slug, content: '<p>Body text</p>').tap(&:publish!)
  end

  def publish_blog(**attrs)
    V7CMS::Page.create!({ title: 'Blog', slug: 'blog', content: '<p>Intro</p>', page_type: 'blog_list',
                          content_source: 'posts' }.merge(attrs)).tap(&:publish!)
  end

  def dynamic(path)
    env 'rack.session', {}
    get path
    last_response.body
  end

  # The built home page and layout page are what an anonymous visitor gets.
  def expect_built_to_match_dynamic
    expect(built('index.html')).to eq(dynamic('/'))
    expect(built('pages/blog/index.html')).to eq(dynamic('/pages/blog')) if built?('pages/blog/index.html')
  end

  def log_in_admin
    user = V7CMS::User.create!(email: 'test@example.com', name: 'Test', provider: 'google_oauth2', uid: '12345', admin: true)
    env 'rack.session', { user_id: user.id }
  end

  def rendered_paths
    paths = []
    allow(V7CMS::StaticSite::Renderer).to receive(:render).and_wrap_original do |original, path|
      paths << path
      original.call(path)
    end
    paths
  end

  describe 'the home page' do
    V7CMS::Page::LAYOUT_PAGE_TYPES.each do |layout|
      it "is built as index.html and equals the response for / in the #{layout} layout" do
        V7CMS::Setting.instance.update!(layout_homepage: layout)
        3.times { |n| publish_post(title: "Story number #{n}", slug: "story-#{n}") }

        expect(built('index.html')).to eq(dynamic('/'))
        expect(built('index.html')).to include('Story number 0', 'Story number 2')
      end
    end

    it 'is built for an empty site' do
      V7CMS::StaticSite.build_all

      expect(built('index.html')).to eq(dynamic('/'))
    end

    it 'has no build host and no admin-only markup, even when an admin triggers the build' do
      log_in_admin
      post_record = V7CMS::Post.create!(title: 'Fresh', slug: 'fresh', content: '<p>Body</p>')
      post "/api/posts/#{post_record.id}/publish", '{}', ajax
      expect(last_response.status).to eq(200)

      html = built('index.html')
      expect(html).not_to include('example.org', 'localhost', 'Preview Mode', 'theme_preview')
      expect(html).to eq(dynamic('/'))
    end

    it 'still renders dynamically from the app when the query string asks for a theme preview' do
      publish_post(title: 'Story', slug: 'story')

      get '/', theme_preview: '1', header_style: 'prominent', primary_color: '#123456'

      expect(last_response.body).to include('<header class="bg-white shadow-lg">', '--color-primary: #123456;')
      expect(last_response.body).not_to eq(built('index.html'))
      expect(built('index.html')).not_to include('#123456')
    end
  end

  describe 'a layout page' do
    it 'is built and equals the response for the page' do
      publish_post(title: 'Story one', slug: 'story-one')
      publish_blog

      expect(built('pages/blog/index.html')).to eq(dynamic('/pages/blog'))
      expect(built('pages/blog/index.html')).to include('Story one', 'Intro')
    end

    it 'renders a form shortcode in its content and loads the form scripts, built and dynamic' do
      form = V7CMS::Form.create!(name: 'Contact', slug: 'contact', published: true)
      form.form_fields.create!(field_type: 'text', name: 'name', label: 'Name', position: 0)
      publish_blog(content: '<p>Write to us</p>[form:contact]')
      forms_script = "<script src=\"/js/forms.js?v=#{V7CMS::VERSION}\"></script>"

      [dynamic('/pages/blog'), built('pages/blog/index.html')].each do |html|
        expect(html).to include('data-form-slug="contact"', forms_script)
        expect(html.scan(forms_script).length).to eq(1)
      end
    end
  end

  describe 'rebuild triggers' do
    let!(:tag) { V7CMS::Tag.create!(name: 'News') }
    let!(:post_record) { publish_post(title: 'Original title', slug: 'original') }

    before { publish_blog }

    def expect_both(*texts)
      %w[index.html pages/blog/index.html].each { |name| expect(built(name)).to include(*texts) }
    end

    def expect_neither(*texts)
      %w[index.html pages/blog/index.html].each { |name| expect(built(name)).not_to include(*texts) }
    end

    it 'adds a newly published post' do
      publish_post(title: 'Brand new story', slug: 'brand-new')

      expect_both('Brand new story', '/posts/brand-new')
      expect_built_to_match_dynamic
    end

    it 'shows a new title when a post is edited and republished' do
      post_record.update!(title: 'Retitled story')
      post_record.publish!

      expect_both('Retitled story')
      expect_neither('Original title')
      expect_built_to_match_dynamic
    end

    it 'drops a post when it is unpublished' do
      post_record.unpublish!

      expect_neither('Original title', '/posts/original')
      expect_built_to_match_dynamic
    end

    it 'drops a post when it is deleted' do
      post_record.destroy!

      expect_neither('Original title', '/posts/original')
      expect_built_to_match_dynamic
    end

    it 'links a post at its new slug when the slug changes' do
      post_record.update!(slug: 'renamed')

      expect_both('/posts/renamed')
      expect_neither('/posts/original')
      expect_built_to_match_dynamic
    end

    it 'follows a tag added to and removed from a post when the layout page filters by that tag' do
      publish_blog(title: 'News', slug: 'news', content_filter_tag_id: tag.id)
      expect(built('pages/news/index.html')).not_to include('Original title')

      log_in_admin
      put "/api/posts/#{post_record.id}", { tag_ids: [tag.id] }.to_json, ajax
      expect(last_response.status).to eq(200)
      expect(built('pages/news/index.html')).to include('Original title')

      put "/api/posts/#{post_record.id}", { tag_ids: [] }.to_json, ajax
      expect(last_response.status).to eq(200)
      expect(built('pages/news/index.html')).not_to include('Original title')
    end

    it 'follows a tag attached directly to a post' do
      publish_blog(title: 'News', slug: 'news', content_filter_tag_id: tag.id)

      post_record.tags << tag
      expect(built('pages/news/index.html')).to include('Original title')

      V7CMS::PostTag.find_by!(post: post_record, tag: tag).destroy!
      expect(built('pages/news/index.html')).not_to include('Original title')
    end

    it 'follows a tag removed through the post association, without a save of the post' do
      publish_blog(title: 'News', slug: 'news', content_filter_tag_id: tag.id)
      post_record.tags << tag
      expect(built('pages/news/index.html')).to include('Original title')

      post_record.tags.delete(tag)
      expect(built('pages/news/index.html')).not_to include('Original title')

      post_record.tags << tag
      post_record.tags = []
      expect(built('pages/news/index.html')).not_to include('Original title')
    end

    [:clear, :delete_all].each do |bulk_removal|
      it "follows tags removed with tags.#{bulk_removal}, without a save of the post" do
        publish_blog(title: 'News', slug: 'news', content_filter_tag_id: tag.id)
        post_record.tags << tag
        expect(built('pages/news/index.html')).to include('Original title')

        post_record.tags.public_send(bulk_removal)

        expect(built('pages/news/index.html')).not_to include('Original title')
      end
    end

    it 'keeps the tagged post listed when tags.clear is rolled back' do
      publish_blog(title: 'News', slug: 'news', content_filter_tag_id: tag.id)
      post_record.tags << tag

      ActiveRecord::Base.transaction do
        post_record.tags.clear
        raise ActiveRecord::Rollback
      end

      expect(built('pages/news/index.html')).to include('Original title')
    end

    it 'keeps the tagged post listed when the removal is rolled back' do
      publish_blog(title: 'News', slug: 'news', content_filter_tag_id: tag.id)
      post_record.tags << tag

      ActiveRecord::Base.transaction do
        post_record.tags.delete(tag)
        raise ActiveRecord::Rollback
      end

      expect(built('pages/news/index.html')).to include('Original title')
    end

    it 'follows a post removed through the tag association' do
      publish_blog(title: 'News', slug: 'news', content_filter_tag_id: tag.id)
      tag.posts << post_record
      expect(built('pages/news/index.html')).to include('Original title')

      tag.posts.delete(post_record)
      expect(built('pages/news/index.html')).not_to include('Original title')

      tag.posts << post_record
      tag.posts = []
      expect(built('pages/news/index.html')).not_to include('Original title')
    end

    [:clear, :delete_all].each do |bulk_removal|
      it "follows posts removed with tag.posts.#{bulk_removal}" do
        publish_blog(title: 'News', slug: 'news', content_filter_tag_id: tag.id)
        tag.posts << post_record
        expect(built('pages/news/index.html')).to include('Original title')

        tag.posts.public_send(bulk_removal)

        expect(built('pages/news/index.html')).not_to include('Original title')
      end
    end

    it 'keeps the tagged post listed when a removal through the tag is rolled back' do
      publish_blog(title: 'News', slug: 'news', content_filter_tag_id: tag.id)
      tag.posts << post_record

      ActiveRecord::Base.transaction do
        tag.posts.clear
        raise ActiveRecord::Rollback
      end
      ActiveRecord::Base.transaction do
        tag.posts.delete(post_record)
        raise ActiveRecord::Rollback
      end

      expect(built('pages/news/index.html')).to include('Original title')
    end

    it 'lists every post again when the tag a layout page filters by is deleted' do
      publish_blog(title: 'News', slug: 'news', content_filter_tag_id: tag.id)
      expect(built('pages/news/index.html')).not_to include('Original title')

      log_in_admin
      delete "/api/tags/#{tag.id}", '', ajax
      expect(last_response.status).to eq(204)

      expect(built('pages/news/index.html')).to include('Original title')
      expect(built('pages/news/index.html')).to eq(dynamic('/pages/news'))
    end

    it 'shows a new site title' do
      V7CMS::Setting.instance.update!(site_title: 'Renamed Site')

      expect_both('Renamed Site')
      expect_built_to_match_dynamic
    end

    it 'follows a theme change (the header style classes)' do
      before = built('index.html')

      V7CMS::Theme.instance.update!(header_style: 'prominent')

      expect(built('index.html')).not_to eq(before)
      expect(built('index.html')).to include('py-8', 'text-3xl')
      expect_built_to_match_dynamic
    end

    it 'shows a new header menu item' do
      expect_neither('Fresh link')

      menu = V7CMS::Menu.create!(name: 'Main', location: 'header')
      menu.menu_items.create!(label: 'Fresh link', link_type: 'custom', url: '/fresh')

      expect_both('Fresh link')
      expect_built_to_match_dynamic
    end

    it 'shows a changed field label of a form embedded in a layout page' do
      form = V7CMS::Form.create!(name: 'Contact', slug: 'contact', published: true)
      field = form.form_fields.create!(field_type: 'text', name: 'name', label: 'Old label', position: 0)
      publish_blog(title: 'Reach', slug: 'reach', content: '<p>Write</p>[form:contact]')
      expect(built('pages/reach/index.html')).to include('Old label')

      field.update!(label: 'New label')

      expect(built('pages/reach/index.html')).to include('New label')
      expect(built('pages/reach/index.html')).to eq(dynamic('/pages/reach'))
    end

    it 'removes the layout page file when the page is unpublished, and keeps the home page' do
      V7CMS::Page.find_by!(slug: 'blog').unpublish!

      expect(built?('pages/blog/index.html')).to be(false)
      expect(built('index.html')).to eq(dynamic('/'))
    end

    it 'removes the layout page file when the page is deleted, and keeps the home page' do
      V7CMS::Page.find_by!(slug: 'blog').destroy!

      expect(built?('pages/blog/index.html')).to be(false)
      expect(built('index.html')).to eq(dynamic('/'))
    end

    it 'leaves the built files byte-identical when a published post gets a saved draft edit' do
      before_home = built('index.html')
      before_list = built('pages/blog/index.html')

      post_record.update!(title: 'Draft only title', content: '<p>Draft only body</p>')

      expect(built('index.html')).to eq(before_home)
      expect(built('pages/blog/index.html')).to eq(before_list)
      expect_neither('Draft only')
    end

    it 'builds nothing for a new unapproved comment' do
      paths = rendered_paths

      post_record.comments.create!(author_name: 'Ann', author_email: 'ann@example.com', content: 'Hi')

      expect(paths).to eq([])
    end

    it 'builds only the post when a comment is approved' do
      comment = post_record.comments.create!(author_name: 'Ann', author_email: 'ann@example.com', content: 'Hi')
      paths = rendered_paths

      comment.update!(approved: true)

      expect(paths).to eq(['/posts/original'])
    end

    it 'builds once for one admin request that changes a post and its tags' do
      log_in_admin
      expect(V7CMS::StaticSite).to receive(:build).once.and_call_original
      expect(V7CMS::StaticSite).not_to receive(:build_all)

      put "/api/posts/#{post_record.id}", { title: 'Edited', tag_ids: [tag.id] }.to_json, ajax

      expect(last_response.status).to eq(200)
    end

    it 'builds once for one admin request that renames a tag' do
      log_in_admin
      expect(V7CMS::StaticSite).to receive(:build).once.and_call_original

      put "/api/tags/#{tag.id}", { name: 'Renamed' }.to_json, ajax

      expect(last_response.status).to eq(200)
    end
  end

  describe 'a full build' do
    let(:build) { V7CMS::StaticSite }

    def write_file(relative, body = 'hand placed')
      FileUtils.mkdir_p(File.dirname(file(relative)))
      File.write(file(relative), body)
    end

    it 'keeps the home page and layout page when nothing changed, and leaves unrelated files alone' do
      publish_post(title: 'Story', slug: 'story')
      publish_blog
      write_file('other.html')
      write_file('admin/index.html')
      write_file('js/app.js')
      home = built('index.html')

      build.build_all

      expect(built('index.html')).to eq(home)
      expect(built?('pages/blog/index.html')).to be(true)
      expect(built('other.html')).to eq('hand placed')
      expect(built('admin/index.html')).to eq('hand placed')
      expect(built('js/app.js')).to eq('hand placed')
    end

    it 'prunes a page file that has no page, and nothing else at the top level' do
      V7CMS::Setting.instance
      V7CMS::Theme.instance
      write_file('pages/gone/index.html')
      write_file('other.html')
      write_file('admin/index.html')

      result = build.build_all

      expect(built?('pages/gone/index.html')).to be(false)
      expect(result[:removed]).to include('pages/gone/index.html')
      expect(built?('index.html')).to be(true)
      expect(built('other.html')).to eq('hand placed')
      expect(built('admin/index.html')).to eq('hand placed')
    end

    it 'prunes a stale index.html owned file that no output corresponds to, without touching the root directory' do
      V7CMS::Setting.instance
      V7CMS::Theme.instance
      write_file('index.html', 'stale home')
      write_file('other.html')
      write_file('admin/index.html')
      allow(V7CMS::StaticSite::Manifest).to receive(:paths).and_return([])

      result = build.build_all

      expect(result[:removed]).to include('index.html')
      expect(built?('index.html')).to be(false)
      expect(Dir.exist?(root)).to be(true)
      expect(built('other.html')).to eq('hand placed')
      expect(built('admin/index.html')).to eq('hand placed')
    end
  end
end

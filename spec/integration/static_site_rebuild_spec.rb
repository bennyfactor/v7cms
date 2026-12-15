# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Static files follow the data', type: :request do
  let(:root) { V7CMS::StaticSite.root }

  def app
    CMS
  end

  def file(relative)
    File.join(root, relative)
  end

  def publish_post(slug: 'hello', title: 'Hello')
    V7CMS::Post.create!(title: title, slug: slug, content: '<p>Body</p>').tap(&:publish!)
  end

  def publish_page(attrs)
    V7CMS::Page.create!({ content: '<p>Body</p>' }.merge(attrs)).tap(&:publish!)
  end

  it 'builds a post when it is published and removes it when unpublished' do
    post_record = publish_post
    expect(File.read(file('posts/hello/index.html'))).to include('Body')

    post_record.unpublish!
    expect(File.exist?(file('posts/hello/index.html'))).to be(false)
  end

  ['..', '.htaccess', 'a?b', 'a.b'].each do |slug|
    it "writes only the home page when a post has the slug #{slug.inspect}" do
      expect { publish_post(slug: slug) }.not_to raise_error

      written = Dir.glob('**/*', File::FNM_DOTMATCH, base: root).reject { |f| f.end_with?('.') }
      expect(written - ['.static-build.lock']).to eq(['index.html'])
      expect(File.read(file('index.html'))).to eq(V7CMS::StaticSite::Renderer.render('/').body)
    end
  end

  it 'removes the old directory when a post slug changes' do
    post_record = publish_post
    post_record.update!(slug: 'hello-again')
    post_record.publish!

    expect(File.exist?(file('posts/hello/index.html'))).to be(false)
    expect(File.exist?(file('posts/hello-again/index.html'))).to be(true)
  end

  it 'removes every old directory when a post slug changes twice in one request' do
    post_record = publish_post

    V7CMS::StaticSite.deferring do
      post_record.update!(slug: 'second')
      post_record.update!(slug: 'third')
      post_record.publish!
    end

    expect(File.exist?(file('posts/hello/index.html'))).to be(false)
    expect(File.exist?(file('posts/second/index.html'))).to be(false)
    expect(File.exist?(file('posts/third/index.html'))).to be(true)
  end

  it 'removes every old directory when a post slug changes twice in one transaction' do
    post_record = publish_post

    ActiveRecord::Base.transaction do
      post_record.update!(slug: 'second')
      post_record.update!(slug: 'third')
      post_record.publish!
    end

    expect(File.exist?(file('posts/hello/index.html'))).to be(false)
    expect(File.exist?(file('posts/second/index.html'))).to be(false)
    expect(File.exist?(file('posts/third/index.html'))).to be(true)
  end

  it 'leaves the files alone when the transaction rolls back' do
    post_record = publish_post

    ActiveRecord::Base.transaction do
      post_record.update!(slug: 'second')
      post_record.update!(slug: 'third')
      raise ActiveRecord::Rollback
    end

    expect(File.exist?(file('posts/hello/index.html'))).to be(true)
    expect(File.exist?(file('posts/third/index.html'))).to be(false)
  end

  it 'still removes the first old slug when a nested savepoint rename rolls back' do
    post_record = publish_post

    ActiveRecord::Base.transaction do
      post_record.update!(slug: 'second')
      ActiveRecord::Base.transaction(requires_new: true) do
        post_record.update!(slug: 'third')
        raise ActiveRecord::Rollback
      end
    end

    expect(post_record.reload.slug).to eq('second')
    expect(File.exist?(file('posts/hello/index.html'))).to be(false)
    expect(File.exist?(file('posts/second/index.html'))).to be(true)
    expect(File.exist?(file('posts/third/index.html'))).to be(false)
  end

  it 'keeps the old file after a full rollback and builds it right on a later unrelated save' do
    post_record = publish_post

    ActiveRecord::Base.transaction do
      post_record.update!(slug: 'second')
      raise ActiveRecord::Rollback
    end
    expect(File.exist?(file('posts/hello/index.html'))).to be(true)

    post_record.reload.update!(title: 'Retitled')

    get '/posts/hello'
    expect(File.read(file('posts/hello/index.html'))).to eq(last_response.body)
    expect(File.exist?(file('posts/second/index.html'))).to be(false)
  end

  it 'removes the file when a post is destroyed' do
    post_record = publish_post
    post_record.destroy!

    expect(File.exist?(file('posts/hello/index.html'))).to be(false)
  end

  it 'rebuilds every file when a setting changes' do
    publish_post
    publish_page(title: 'About', slug: 'about')

    V7CMS::Setting.instance.update!(footer_text: 'Brand new footer')

    expect(File.read(file('posts/hello/index.html'))).to include('Brand new footer')
    expect(File.read(file('pages/about/index.html'))).to include('Brand new footer')
  end

  it 'rebuilds the parent when a child page is published' do
    parent = publish_page(title: 'Parent', slug: 'parent')
    publish_page(title: 'Newborn child', slug: 'child', parent: parent)

    expect(File.read(file('pages/parent/index.html'))).to include('Newborn child')
  end

  it 'moves descendants when a parent slug changes' do
    parent = publish_page(title: 'Parent', slug: 'parent')
    publish_page(title: 'Child', slug: 'child', parent: parent)

    parent.update!(slug: 'moved')
    parent.publish!

    expect(File.exist?(file('pages/parent/child/index.html'))).to be(false)
    expect(File.exist?(file('pages/moved/child/index.html'))).to be(true)
  end

  it 'rebuilds pages that embed a form when the form changes' do
    form = V7CMS::Form.create!(name: 'Contact', slug: 'contact', published: true)
    publish_page(title: 'Reach us', slug: 'reach', content: '[form:contact]')
    expect(File.read(file('pages/reach/index.html'))).to include('data-form-slug="contact"')

    form.update!(published: false)

    expect(File.read(file('pages/reach/index.html'))).not_to include('data-form-slug="contact"')
  end

  it 'builds a layout-template page like any other page' do
    publish_post
    publish_page(title: 'Blog', slug: 'blog', page_type: 'blog_list', content_source: 'posts')

    expect(File.read(file('pages/blog/index.html'))).to include('Hello')
  end

  it 'does not publish draft edits' do
    post_record = publish_post
    post_record.update!(content: '<p>Secret draft</p>')

    expect(File.read(file('posts/hello/index.html'))).not_to include('Secret draft')
  end

  it 'never shows a draft when the post was published without content' do
    post_record = V7CMS::Post.create!(title: 'Empty', slug: 'empty', content: nil)
    post_record.publish!
    post_record.update!(content: '<p>Secret draft</p>')

    get '/posts/empty'

    expect(File.read(file('posts/empty/index.html'))).not_to include('Secret draft')
    expect(last_response.body).not_to include('Secret draft')
  end

  it 'shows the published title of related pages when a title is edited in draft' do
    parent = publish_page(title: 'Parent', slug: 'parent')
    child = publish_page(title: 'Child', slug: 'child', parent: parent)

    child.update!(title: 'Draft child title')
    parent.update!(title: 'Draft parent title')
    V7CMS::StaticSite.build(['/pages/parent', '/pages/parent/child'])

    expect(File.read(file('pages/parent/index.html'))).to include('Child').and(satisfy { |h| !h.include?('Draft child title') })
    expect(File.read(file('pages/parent/child/index.html')))
      .to include('Back to Parent').and(satisfy { |h| !h.include?('Draft parent title') })
  end

  it 'shows the published title of ancestors in the breadcrumbs' do
    grandparent = publish_page(title: 'Grand', slug: 'grand')
    parent = publish_page(title: 'Middle', slug: 'middle', parent: grandparent)
    publish_page(title: 'Leaf', slug: 'leaf', parent: parent)
    grandparent.update!(title: 'Draft grand title')

    V7CMS::StaticSite.build(['/pages/grand/middle/leaf'])

    expect(File.read(file('pages/grand/middle/leaf/index.html'))).not_to include('Draft grand title')
  end

  context 'with a draft edit made after publishing' do
    let(:published_at) { Time.utc(2020, 1, 2, 12) }
    let(:edited_at) { Time.utc(2030, 5, 6, 12) }

    def age_published_version(record)
      record.published_version.update_columns(created_at: published_at)
      record.update_columns(updated_at: edited_at)
    end

    it 'keeps the post date it was published with' do
      post_record = publish_post
      age_published_version(post_record)

      V7CMS::StaticSite.build(['/posts/hello'])

      html = File.read(file('posts/hello/index.html'))
      expect(html).to include('Updated January 02, 2020')
      expect(html).not_to include('May 06, 2030')
    end

    it 'keeps the page date it was published with' do
      page = publish_page(title: 'About', slug: 'about')
      age_published_version(page)

      V7CMS::StaticSite.build(['/pages/about'])

      html = File.read(file('pages/about/index.html'))
      expect(html).to include('Updated January 02, 2020')
      expect(html).not_to include('May 06, 2030')
    end
  end

  it 'rebuilds a published page converted to a layout page and keeps its child' do
    parent = publish_page(title: 'Parent', slug: 'parent')
    publish_page(title: 'Child', slug: 'child', parent: parent)
    standard = File.read(file('pages/parent/index.html'))

    parent.update!(page_type: 'blog_list')
    parent.publish!

    get '/pages/parent'
    expect(File.read(file('pages/parent/index.html'))).to eq(last_response.body).and(satisfy { |html| html != standard })
    expect(File.exist?(file('pages/parent/child/index.html'))).to be(true)
  end

  it 'removes an unpublished parent but keeps the child, which the route still serves' do
    parent = publish_page(title: 'Parent', slug: 'parent')
    publish_page(title: 'Child', slug: 'child', parent: parent)

    parent.unpublish!

    expect(File.exist?(file('pages/parent/index.html'))).to be(false)
    expect(File.exist?(file('pages/parent/child/index.html'))).to be(true)
    get '/pages/parent/child'
    expect(last_response.status).to eq(200)
  end

  context 'when destroying a record with dependents outside a request' do
    it 'rebuilds once for a menu with three items' do
      menu = V7CMS::Menu.create!(name: 'Main', location: 'header')
      3.times { |i| menu.menu_items.create!(label: "Item #{i}", link_type: 'custom', url: '/x') }

      expect(V7CMS::StaticSite).to receive(:build_all).once.and_call_original

      menu.destroy!
    end

    it 'rebuilds once for a form with three fields' do
      form = V7CMS::Form.create!(name: 'Contact', slug: 'contact', published: true)
      3.times { |i| form.form_fields.create!(field_type: 'text', name: "f#{i}", label: "Field #{i}") }

      expect(V7CMS::StaticSite).to receive(:build_all).once.and_call_original

      form.destroy!
    end

    it 'rebuilds once for a page with two children' do
      parent = publish_page(title: 'Parent', slug: 'parent')
      2.times { |i| V7CMS::Page.create!(title: "Kid #{i}", slug: "kid-#{i}", content: 'x', parent: parent) }

      expect(V7CMS::StaticSite).to receive(:build_all).once.and_call_original

      parent.destroy!
    end

    it 'rebuilds once for a menu item with nested children' do
      menu = V7CMS::Menu.create!(name: 'Main', location: 'header')
      top = menu.menu_items.create!(label: 'Top', link_type: 'custom', url: '/x')
      2.times { |i| menu.menu_items.create!(label: "Sub #{i}", link_type: 'custom', url: '/y', parent: top) }

      expect(V7CMS::StaticSite).to receive(:build_all).once.and_call_original

      top.destroy!
    end
  end

  it 'regenerates theme.css before reporting a theme change' do
    theme = V7CMS::Theme.instance

    expect(V7CMS::ThemeGenerator).to receive(:generate_and_write).with(theme).ordered
    expect(V7CMS::StaticSite).to receive(:changed).with(theme).ordered

    theme.update!(font_body: 'Georgia')
  end

  it 'shows reordered form fields in pages that embed the form' do
    user = V7CMS::User.create!(email: 'test@example.com', name: 'Test', provider: 'google_oauth2', uid: '12345', admin: true)
    form = V7CMS::Form.create!(name: 'Contact', slug: 'contact', published: true)
    first = form.form_fields.create!(field_type: 'text', name: 'alpha', label: 'Alpha label')
    second = form.form_fields.create!(field_type: 'text', name: 'omega', label: 'Omega label')
    first.update_columns(position: 0)
    second.update_columns(position: 1)
    publish_page(title: 'Reach us', slug: 'reach', content: '[form:contact]')
    html = File.read(file('pages/reach/index.html'))
    expect(html.index('Alpha label')).to be < html.index('Omega label')

    env 'rack.session', { user_id: user.id }
    put "/api/forms/#{form.id}/reorder-fields", { field_ids: [second.id, first.id] }.to_json,
        { 'CONTENT_TYPE' => 'application/json', 'HTTP_X_REQUESTED_WITH' => 'XMLHttpRequest' }

    expect(last_response.status).to eq(200)
    html = File.read(file('pages/reach/index.html'))
    expect(html.index('Omega label')).to be < html.index('Alpha label')
  end

  context 'when an admin publishes through the API' do
    let(:user) { V7CMS::User.create!(email: 'test@example.com', name: 'Test', provider: 'google_oauth2', uid: '12345', admin: true) }
    let(:ajax) { { 'CONTENT_TYPE' => 'application/json', 'HTTP_X_REQUESTED_WITH' => 'XMLHttpRequest' } }
    let(:draft) { V7CMS::Post.create!(title: 'Fresh', slug: 'fresh', content: '<p>Body</p>') }

    before { env 'rack.session', { user_id: user.id } }

    it 'builds the same page an anonymous visitor gets, without the preview banner' do
      post "/api/posts/#{draft.id}/publish", '{}', ajax
      expect(last_response.status).to eq(200)

      env 'rack.session', {}
      get '/posts/fresh'

      built = File.read(file('posts/fresh/index.html'))
      expect(built).to eq(last_response.body)
      expect(built).not_to include('Preview Mode')
    end

    it 'still answers normally, and logs the failure, when the static build raises' do
      logger = instance_double(Logger, error: nil)
      allow(V7CMS::StaticSite).to receive(:logger).and_return(logger)
      allow(V7CMS::StaticSite::Renderer).to receive(:render).and_raise('renderer exploded')
      expect(logger).to receive(:error).with(a_string_including('Static build failed for /posts/fresh'))

      post "/api/posts/#{draft.id}/publish", '{}', ajax

      expect(last_response.status).to eq(200)
      expect(JSON.parse(last_response.body).dig('post', 'slug')).to eq('fresh')
    end
  end

  context 'with a menu reorder request' do
    let(:user) { V7CMS::User.create!(email: 'test@example.com', name: 'Test', provider: 'google_oauth2', uid: '12345', admin: true) }
    let(:menu) { V7CMS::Menu.create!(name: 'Main', location: 'header') }
    let(:items) do
      %w[One Two Three].map { |label| menu.menu_items.create!(label: label, link_type: 'custom', url: '/x') }
    end

    before do
      publish_post
      items
      env 'rack.session', { user_id: user.id }
    end

    it 'rebuilds once for a menu reorder request' do
      expect(V7CMS::StaticSite).to receive(:build_all).once.and_call_original

      put "/api/menus/#{menu.id}/reorder",
          { items: items.each_with_index.map { |item, i| { id: item.id, position: 3 - i, parent_id: nil } } }.to_json,
          { 'CONTENT_TYPE' => 'application/json', 'HTTP_X_REQUESTED_WITH' => 'XMLHttpRequest' }

      expect(last_response.status).to eq(200)
    end
  end
end

# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Lists show published content only', type: :request do
  def app
    CMS
  end

  def draft_edit(record)
    record.update!(title: 'Draft title', content: '<p>Draft body</p>')
  end

  def publish_posts(count)
    Array.new(count) do |n|
      V7CMS::Post.create!(title: "Published title #{n}", slug: "post-#{n}", content: "<p>Published body #{n}</p>").tap(&:publish!)
    end
  end

  def expect_published_only
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include('Published title')
    expect(last_response.body).not_to include('Draft title')
    expect(last_response.body).not_to include('Draft body')
  end

  V7CMS::Page::LAYOUT_PAGE_TYPES.each do |layout|
    it "shows the published post in the #{layout} home page" do
      V7CMS::Setting.instance.update!(layout_homepage: layout)
      posts = publish_posts(4)
      posts.each { |post| draft_edit(post) }

      get '/'

      expect_published_only
      expect(last_response.body).to include('Published body') unless layout == 'portfolio'
    end
  end

  describe 'a layout page listing posts' do
    before do
      V7CMS::Page.create!(title: 'Blog', slug: 'blog', content: '<p>Intro</p>', page_type: 'blog_list',
                          content_source: 'posts').publish!
    end

    it 'shows the published title and excerpt' do
      publish_posts(3).each { |post| draft_edit(post) }

      get '/pages/blog'

      expect_published_only
      expect(last_response.body).to include('Published body')
    end

    it 'shows the published title and excerpt on the vanity path' do
      publish_posts(3).each { |post| draft_edit(post) }

      get '/blog'

      expect_published_only
      expect(last_response.body).to include('Published body')
    end
  end

  describe 'a layout page listing child pages' do
    let!(:parent) do
      V7CMS::Page.create!(title: 'Parent', slug: 'parent', content: '<p>Intro</p>', page_type: 'blog_list',
                          content_source: 'children').tap(&:publish!)
    end
    let!(:child) do
      V7CMS::Page.create!(title: 'Published title', slug: 'kid', content: '<p>Published body</p>',
                          parent: parent).tap(&:publish!)
    end

    it 'shows the published child, not the draft' do
      draft_edit(child)

      get '/pages/parent'

      expect_published_only
      expect(last_response.body).to include('Published body')
    end

    context 'with several children and a draft rename of one' do
      before do
        child.destroy
        %w[Alpha Beta].each do |name|
          V7CMS::Page.create!(title: name, slug: name.downcase, content: 'x', parent: parent).publish!
        end
        V7CMS::Page.find_by!(slug: 'alpha').update!(title: 'Zulu')
      end

      it 'keeps the order of the published titles' do
        get '/pages/parent'

        expect(last_response.body.index('Alpha')).to be < last_response.body.index('Beta')
      end

      it 'applies the limit to the published order' do
        parent.update!(items_limit: 1)
        parent.publish!

        get '/pages/parent'

        expect(last_response.body).to include('Alpha')
        expect(last_response.body).not_to include('Beta')
      end
    end

    it 'links the child by its full path' do
      get '/pages/parent'

      expect(last_response.body).to include('href="/pages/parent/kid"')
      expect(last_response.body).not_to include('href="/pages/kid"')
    end
  end

  describe "a layout page's own intro" do
    it 'shows the published title and content after a draft edit' do
      page = V7CMS::Page.create!(title: 'Published title', slug: 'blog', content: '<p>Published body</p>',
                                 page_type: 'blog_list', content_source: 'posts').tap(&:publish!)
      draft_edit(page)

      get '/pages/blog'

      expect_published_only
      expect(last_response.body).to include('Published body')
    end
  end

  describe 'query count' do
    def query_count(&)
      count = 0
      counter = lambda do |_name, _start, _finish, _id, payload|
        count += 1 unless payload[:name] == 'SCHEMA' || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE)/i)
      end
      ActiveSupport::Notifications.subscribed(counter, 'sql.active_record', &)
      count
    end

    it 'does not grow with the number of posts on the home page' do
      publish_posts(2)
      get '/' # warm up
      few = query_count { get '/' }

      V7CMS::Post.create!(title: 'More', slug: 'more-1', content: '<p>x</p>').publish!
      V7CMS::Post.create!(title: 'More', slug: 'more-2', content: '<p>x</p>').publish!
      V7CMS::Post.create!(title: 'More', slug: 'more-3', content: '<p>x</p>').publish!
      V7CMS::Post.create!(title: 'More', slug: 'more-4', content: '<p>x</p>').publish!
      many = query_count { get '/' }

      expect(many).to eq(few)
    end

    it 'does not grow with the number of child pages on a layout page' do
      parent = V7CMS::Page.create!(title: 'Parent', slug: 'parent', content: 'x', page_type: 'blog_list',
                                   content_source: 'children').tap(&:publish!)
      2.times { |n| V7CMS::Page.create!(title: "C#{n}", slug: "c#{n}", content: 'x', parent: parent).publish! }
      get '/pages/parent'
      few = query_count { get '/pages/parent' }

      4.times { |n| V7CMS::Page.create!(title: "D#{n}", slug: "d#{n}", content: 'x', parent: parent).publish! }
      many = query_count { get '/pages/parent' }

      expect(many).to eq(few)
    end
  end
end

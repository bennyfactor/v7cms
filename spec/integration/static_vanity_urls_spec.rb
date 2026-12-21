# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Static vanity URLs', type: :request do
  let(:old_hero) { 'https://cdn.test/old.jpg' }
  let(:new_hero) { 'https://cdn.test/new.jpg' }

  def app
    CMS
  end

  def built(relative)
    File.read(File.join(V7CMS::StaticSite.root, relative))
  end

  def dynamic(path)
    env 'rack.session', {}
    get path
    last_response.body
  end

  def publish_page(**attrs)
    V7CMS::Page.create!({ title: 'About', slug: 'about', content: '<p>Body</p>' }.merge(attrs)).tap(&:publish!)
  end

  describe 'one built file serves the page and its vanity URL' do
    it 'matches the vanity response for a standard page' do
      publish_page(hero_image_url: old_hero)

      expect(built('pages/about/index.html')).to eq(dynamic('/about'))
      expect(built('pages/about/index.html')).to eq(dynamic('/pages/about'))
    end

    it 'matches the vanity response for a nested page' do
      parent = publish_page(title: 'Parent', slug: 'parent')
      publish_page(title: 'Child', slug: 'child', parent_id: parent.id)

      expect(built('pages/parent/child/index.html')).to eq(dynamic('/parent/child'))
    end

    it 'matches the vanity response for a layout page' do
      V7CMS::Post.create!(title: 'Story', slug: 'story', content: '<p>Text</p>').publish!
      publish_page(title: 'Blog', slug: 'blog', page_type: 'blog_list', content_source: 'posts')

      expect(built('pages/blog/index.html')).to include('Story')
      expect(built('pages/blog/index.html')).to eq(dynamic('/blog'))
    end
  end

  describe 'the hero image waits for publish' do
    it 'shows the old image everywhere until publish, then the new one' do
      parent = publish_page(title: 'Gallery', slug: 'gallery', page_type: 'blog_grid', content_source: 'children')
      child = publish_page(title: 'Child', slug: 'child', parent_id: parent.id, hero_image_url: old_hero)

      child.update!(hero_image_url: new_hero)

      [dynamic('/pages/gallery/child'), dynamic('/gallery/child'), built('pages/gallery/child/index.html'),
       dynamic('/pages/gallery'), dynamic('/gallery'), built('pages/gallery/index.html'),].each do |body|
        expect(body).to include(old_hero)
        expect(body).not_to include(new_hero)
      end

      child.reload.publish!

      [dynamic('/pages/gallery/child'), dynamic('/gallery/child'), built('pages/gallery/child/index.html'),
       dynamic('/pages/gallery'), dynamic('/gallery'), built('pages/gallery/index.html'),].each do |body|
        expect(body).to include(new_hero)
        expect(body).not_to include(old_hero)
      end
    end
  end
end

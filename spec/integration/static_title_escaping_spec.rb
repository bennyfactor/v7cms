# frozen_string_literal: true

require 'spec_helper'
require 'nokogiri'

RSpec.describe 'Titles printed in the body of built files', type: :request do
  let(:post_title) { 'Fish & <b>Chips</b>' }

  def built(relative)
    File.read(File.join(V7CMS::StaticSite.root, relative))
  end

  def doc(relative)
    Nokogiri::HTML(built(relative))
  end

  def publish_post(**attrs)
    V7CMS::Post.create!({ title: 'Hello', slug: 'hello', content: '<p>Body</p>' }.merge(attrs)).tap(&:publish!)
  end

  def publish_page(**attrs)
    V7CMS::Page.create!({ title: 'About', slug: 'about', content: '<p>Body</p>' }.merge(attrs)).tap(&:publish!)
  end

  shared_examples 'a post title shown as text' do
    it 'prints the title as the h1 text' do
      publish_post(title: post_title)

      expect(doc('posts/hello/index.html').at('h1').text).to eq(post_title)
    end

    it 'prints no element from the title' do
      publish_post(title: post_title)

      expect(doc('posts/hello/index.html').at('h1').at('b')).to be_nil
    end

    it 'escapes a plain ampersand once' do
      publish_post(title: 'Fish & Chips')

      expect(built('posts/hello/index.html')).to include('>Fish &amp; Chips</h1>')
    end
  end

  context 'with the standard post layout' do
    before { V7CMS::Setting.instance.update!(layout_post: '') }

    it_behaves_like 'a post title shown as text'
  end

  context 'with the minimal post layout' do
    before { V7CMS::Setting.instance.update!(layout_post: 'minimal') }

    it_behaves_like 'a post title shown as text'
  end

  describe 'page titles' do
    let(:parent_title) { 'Fish & <b>Chips</b>' }
    let(:child_title) { 'Kids <i>menu</i>' }
    let!(:parent) { publish_page(title: parent_title, slug: 'food') }

    before { publish_page(title: child_title, slug: 'kids', parent_id: parent.id) }

    it 'prints the page title as the h1 text' do
      expect(doc('pages/food/index.html').at('h1').text).to eq(parent_title)
    end

    it 'prints no element from the page title' do
      expect(doc('pages/food/index.html').at('h1').at('b')).to be_nil
    end

    it 'prints the child title as plain link text' do
      link = doc('pages/food/index.html').at('section a')

      expect(link.text.strip).to eq(child_title)
    end

    it 'prints no element from the child title in the link' do
      expect(doc('pages/food/index.html').at('section a').at('i')).to be_nil
    end

    it 'prints the parent title as plain text in the child breadcrumb' do
      link = doc('pages/food/kids/index.html').at('nav ol a')

      expect(link.text.strip).to eq(parent_title)
    end

    it 'prints the parent title as plain text in the back link' do
      link = doc('pages/food/kids/index.html').at('footer a')

      expect(link.text.strip).to eq("← Back to #{parent_title}")
    end

    it 'prints no element from the parent title in the breadcrumb or back link' do
      page = doc('pages/food/kids/index.html')

      expect(page.at('nav ol a b') || page.at('footer a b')).to be_nil
    end

    it 'escapes a plain ampersand once' do
      expect(built('pages/food/index.html')).to include('Fish &amp; &lt;b&gt;Chips&lt;/b&gt;</h1>')
    end
  end

  describe 'site name and tagline' do
    before do
      V7CMS::Setting.instance.update!(site_title: "Ben's <em>Site</em>", site_tagline: 'Fish & <chips')
      publish_post
    end

    it 'prints the site title as text in the header link' do
      expect(doc('posts/hello/index.html').at('header a[href="/"]').text).to eq("Ben's <em>Site</em>")
    end

    it 'prints no element inside the header link' do
      expect(doc('posts/hello/index.html').at('header a[href="/"]').at('em')).to be_nil
    end

    it 'prints the tagline as text' do
      expect(doc('posts/hello/index.html').at('header p').text).to eq('Fish & <chips')
    end
  end

  describe 'menu labels' do
    it 'prints a menu label as text' do
      menu = V7CMS::Menu.create!(name: 'Main', location: 'header')
      menu.menu_items.create!(label: 'Q & <b>A</b>', link_type: 'custom', url: '/qa')
      publish_post

      expect(doc('posts/hello/index.html').at('#main-nav a[href="/qa"]').text).to eq('Q & <b>A</b>')
    end
  end
end

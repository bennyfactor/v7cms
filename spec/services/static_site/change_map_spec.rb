# frozen_string_literal: true

require 'spec_helper'

RSpec.describe V7CMS::StaticSite::ChangeMap do
  describe '.paths_for' do
    it 'rebuilds everything for site-wide records' do
      records = [V7CMS::Setting.instance, V7CMS::Theme.instance, V7CMS::Menu.new,
                 V7CMS::MenuItem.new, V7CMS::Form.new, V7CMS::FormField.new,]

      expect(records.map { |record| described_class.paths_for(record) }).to all(eq(:all))
    end

    it 'rebuilds everything for any page' do
      page = V7CMS::Page.create!(title: 'About', slug: 'about', content: 'x')

      expect(described_class.paths_for(page)).to eq(:all)
    end

    it 'rebuilds the post, the home page and the published layout pages for an ordinary post change' do
      post_record = V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x')
      V7CMS::Page.create!(title: 'Blog', slug: 'blog', content: 'x', page_type: 'blog_list').publish!
      V7CMS::Page.create!(title: 'Draft list', slug: 'draft-list', content: 'x', page_type: 'blog_grid')
      V7CMS::Page.create!(title: 'About', slug: 'about', content: 'x').publish!

      expect(described_class.paths_for(post_record)).to contain_exactly('/posts/hello', '/', '/pages/blog', *%w[/feed/rss /feed/atom /sitemap.xml])
    end

    it 'includes the old path when a post slug changes' do
      post_record = V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x')
      post_record.update!(slug: 'hello-again')

      expect(described_class.paths_for(post_record)).to contain_exactly('/posts/hello-again', '/posts/hello', '/', *%w[/feed/rss /feed/atom /sitemap.xml])
    end

    it 'rebuilds everything when a menu links to the post' do
      post_record = V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x')
      menu = V7CMS::Menu.create!(name: 'Main', location: 'header')
      menu.menu_items.create!(label: 'Hello', link_type: 'post', linkable: post_record)

      expect(described_class.paths_for(post_record)).to eq(:all)
    end

    it 'rebuilds only the post of a comment, even when a menu links to the post' do
      post_record = V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x')
      menu = V7CMS::Menu.create!(name: 'Main', location: 'header')
      menu.menu_items.create!(label: 'Hello', link_type: 'post', linkable: post_record)
      comment = post_record.comments.create!(author_name: 'Ann', author_email: 'ann@example.com', content: 'Hi')

      expect(described_class.paths_for(comment)).to eq(['/posts/hello'])
    end

    it 'maps a comment on a post with an unbuildable slug to nothing' do
      post_record = V7CMS::Post.create!(title: 'Odd', slug: 'a.b', content: 'x')
      comment = post_record.comments.create!(author_name: 'Ann', author_email: 'ann@example.com', content: 'Hi')

      expect(described_class.paths_for(comment)).to eq([])
    end

    it 'rebuilds only the list paths for a tag or a post tag' do
      post_record = V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x')
      tag = V7CMS::Tag.create!(name: 'News')
      V7CMS::Page.create!(title: 'Nested', slug: 'nested', content: 'x').publish!
      parent = V7CMS::Page.find_by!(slug: 'nested')
      V7CMS::Page.create!(title: 'Blog', slug: 'blog', content: 'x', page_type: 'blog_list', parent: parent).publish!

      expect(described_class.paths_for(tag)).to contain_exactly('/', '/pages/nested/blog')
      expect(described_class.paths_for(V7CMS::PostTag.new(post: post_record, tag: tag))).to contain_exactly('/', '/pages/nested/blog')
    end

    it 'drops a layout page path the builder cannot write' do
      V7CMS::Page.create!(title: 'Blog', slug: 'blog', content: 'x', page_type: 'blog_list').publish!
      allow(V7CMS::StaticSite::Manifest).to receive(:file_for).and_call_original
      allow(V7CMS::StaticSite::Manifest).to receive(:file_for).with('/pages/blog').and_return(nil)

      expect(described_class.list_paths).to eq(['/'])
    end

    it 'returns nothing for records that appear in no built file' do
      expect(described_class.paths_for(V7CMS::User.new)).to eq([])
    end

    describe 'feeds and the sitemap' do
      let(:feed_paths) { %w[/feed/rss /feed/atom /sitemap.xml] }

      it 'adds them to a post change when the site URL is set' do
        V7CMS::Setting.instance.update!(site_url: 'https://example.com')
        post_record = V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x')

        expect(described_class.paths_for(post_record)).to contain_exactly('/posts/hello', '/', *feed_paths)
      end

      it 'adds them while the site URL is blank too, so the builder can remove stale files' do
        post_record = V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x')

        expect(described_class.paths_for(post_record)).to contain_exactly('/posts/hello', '/', *feed_paths)
      end

      it 'does not add them for tags, post tags or comments' do
        V7CMS::Setting.instance.update!(site_url: 'https://example.com')
        post_record = V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x')
        tag = V7CMS::Tag.create!(name: 'News')
        comment = post_record.comments.create!(author_name: 'Ann', author_email: 'ann@example.com', content: 'Hi')

        expect(described_class.paths_for(tag)).to eq(['/'])
        expect(described_class.paths_for(V7CMS::PostTag.new(post: post_record, tag: tag))).to eq(['/'])
        expect(described_class.paths_for(comment)).to eq(['/posts/hello'])
      end

      it 'still rebuilds everything for pages and settings' do
        expect(described_class.paths_for(V7CMS::Page.create!(title: 'A', slug: 'a', content: 'x'))).to eq(:all)
        expect(described_class.paths_for(V7CMS::Setting.instance)).to eq(:all)
      end
    end
  end
end

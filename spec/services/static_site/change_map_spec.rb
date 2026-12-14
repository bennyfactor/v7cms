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

    it 'rebuilds only the post for an ordinary post change' do
      post_record = V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x')

      expect(described_class.paths_for(post_record)).to eq(['/posts/hello'])
    end

    it 'includes the old path when a post slug changes' do
      post_record = V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x')
      post_record.update!(slug: 'hello-again')

      expect(described_class.paths_for(post_record)).to contain_exactly('/posts/hello-again', '/posts/hello')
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

    it 'returns nothing for records that appear in no built file' do
      expect(described_class.paths_for(V7CMS::Tag.new)).to eq([])
    end
  end
end

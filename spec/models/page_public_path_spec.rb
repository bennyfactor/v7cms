# frozen_string_literal: true

require_relative '../spec_helper'

RSpec.describe V7CMS::Page do
  # Creates a page the validation would refuse, the way old data got there.
  def create_unchecked(attrs)
    page = described_class.new({ title: attrs[:slug] }.merge(attrs))
    page.save!(validate: false)
    page
  end

  describe '#public_path' do
    it 'is the vanity address of a top-level page' do
      expect(described_class.create!(title: 'About', slug: 'about').public_path).to eq('/about')
    end

    it 'is the vanity address of a nested page' do
      parent = described_class.create!(title: 'Services', slug: 'services')
      child = described_class.create!(title: 'Web', slug: 'web', parent: parent)
      expect(child.public_path).to eq('/services/web')
    end

    it 'is under /pages for a page with the slug api' do
      expect(create_unchecked(slug: 'api').public_path).to eq('/pages/api')
    end

    it 'is under /pages for a child of the api page' do
      parent = create_unchecked(slug: 'api')
      child = described_class.create!(title: 'Guide', slug: 'guide', parent: parent)
      expect(child.public_path).to eq('/pages/api/guide')
    end

    it 'keeps the vanity address when the slug only starts with api' do
      expect(described_class.create!(title: 'Apiary', slug: 'apiary').public_path).to eq('/apiary')
    end

    it 'keeps the vanity address when api is not the first segment' do
      parent = described_class.create!(title: 'Docs', slug: 'docs')
      child = described_class.create!(title: 'Api', slug: 'api', parent: parent)
      expect(child.public_path).to eq('/docs/api')
    end

    it 'falls back to the slug when no full path is stored' do
      expect(described_class.new(slug: 'loose').public_path).to eq('/loose')
      expect(described_class.new(slug: 'api').public_path).to eq('/pages/api')
    end
  end

  describe 'the top-level api slug' do
    it 'refuses a new top-level page with the slug api' do
      page = described_class.new(title: 'Api', slug: 'api')
      expect(page).not_to be_valid
      expect(page.errors[:slug].join).to include('api').and include('reserved')
    end

    it 'refuses renaming a page to api' do
      page = described_class.create!(title: 'Docs', slug: 'docs')
      page.slug = 'api'
      expect(page).not_to be_valid
    end

    it 'refuses moving a page called api to the top level' do
      parent = described_class.create!(title: 'Docs', slug: 'docs')
      page = described_class.create!(title: 'Api', slug: 'api', parent: parent)
      page.parent_id = nil
      expect(page).not_to be_valid
    end

    it 'allows the slug api below a parent' do
      parent = described_class.create!(title: 'Docs', slug: 'docs')
      expect(described_class.new(title: 'Api', slug: 'api', parent: parent)).to be_valid
    end

    it 'allows other slugs that start with api' do
      expect(described_class.new(title: 'Apiary', slug: 'apiary')).to be_valid
    end

    it 'lets an existing top-level api page be saved while slug and parent stay as they are' do
      page = create_unchecked(slug: 'api')
      page = described_class.find(page.id)
      page.content = '<p>edited</p>'
      expect(page.save).to be(true)
    end

    it 'allows a child below an existing top-level api page' do
      parent = create_unchecked(slug: 'api')
      child = described_class.new(title: 'Guide', slug: 'guide', parent: parent)
      expect(child).to be_valid
    end
  end
end

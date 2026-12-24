require 'spec_helper'

migration_file = Dir[File.expand_path('../../db/migrate/*_backfill_hero_image_url_on_published_versions.rb', __dir__)].first
require migration_file

RSpec.describe BackfillHeroImageUrlOnPublishedVersions do
  def run_up
    described_class.new.tap { |m| m.instance_variable_set(:@connection, ActiveRecord::Base.connection) }.up
  end

  def published_page(hero: nil)
    page = V7CMS::Page.create!(title: 'Test', slug: "p-#{SecureRandom.hex(3)}", hero_image_url: hero)
    page.publish!
    page
  end

  def metadata_of(page)
    JSON.parse(V7CMS::ContentVersion.find(page.published_version_id).metadata)
  end

  def set_metadata(page, value)
    V7CMS::ContentVersion.where(id: page.published_version_id).update_all(metadata: value)
  end

  it 'records the live hero image on a published version that has no such key' do
    page = published_page
    set_metadata(page, { 'title' => 'Old' }.to_json)
    page.update_columns(hero_image_url: 'https://a.test/live.jpg')

    run_up

    expect(metadata_of(page)).to include('title' => 'Old', 'hero_image_url' => 'https://a.test/live.jpg')
  end

  it 'records a null value when the page has no hero image' do
    page = published_page
    set_metadata(page, {}.to_json)

    run_up

    expect(metadata_of(page)).to eq('hero_image_url' => nil)
  end

  it 'leaves a version that already has the key untouched, even when it is null' do
    page = published_page(hero: 'https://a.test/published.jpg')
    page.update_columns(hero_image_url: 'https://a.test/draft.jpg')
    other = published_page
    other.update_columns(hero_image_url: 'https://a.test/draft2.jpg')

    run_up

    expect(metadata_of(page)['hero_image_url']).to eq('https://a.test/published.jpg')
    expect(metadata_of(other)['hero_image_url']).to be_nil
  end

  it 'treats blank or invalid metadata as an empty object' do
    blank = published_page
    set_metadata(blank, nil)
    broken = published_page
    set_metadata(broken, '{not json')
    listed = published_page
    set_metadata(listed, '[1,2]')
    [blank, broken, listed].each { |page| page.update_columns(hero_image_url: 'https://a.test/x.jpg') }

    expect { run_up }.not_to raise_error

    [blank, broken, listed].each { |page| expect(metadata_of(page)).to eq('hero_image_url' => 'https://a.test/x.jpg') }
  end

  it 'does not touch draft pages or fire callbacks' do
    draft = V7CMS::Page.create!(title: 'Draft', slug: 'draft-only')
    published = published_page
    set_metadata(published, {}.to_json)

    expect { run_up }.not_to(change { [draft.reload.updated_at, published.reload.updated_at, V7CMS::Page.count] })
  end

  it 'is a no-op when run twice' do
    page = published_page
    set_metadata(page, {}.to_json)
    page.update_columns(hero_image_url: 'https://a.test/live.jpg')
    run_up
    first = V7CMS::ContentVersion.find(page.published_version_id).metadata

    page.update_columns(hero_image_url: 'https://a.test/changed.jpg')
    run_up

    expect(V7CMS::ContentVersion.find(page.published_version_id).metadata).to eq(first)
  end

  it 'is irreversible' do
    expect { described_class.new.down }.to raise_error(ActiveRecord::IrreversibleMigration)
  end
end

# frozen_string_literal: true

require 'spec_helper'
require 'active_support/testing/time_helpers'

RSpec.describe 'Feed-level timestamp', type: :request do
  include ActiveSupport::Testing::TimeHelpers

  def files = { '/feed/rss' => 'feed/rss.built', '/feed/atom' => 'feed/atom.built', '/sitemap.xml' => 'sitemap.built' }
  def first_day = Time.utc(2031, 1, 1, 12, 0, 0)
  def second_day = Time.utc(2031, 1, 2, 12, 0, 0)
  def third_day = Time.utc(2031, 1, 3, 12, 0, 0)

  let!(:older) { travel_to(first_day) { publish_post(title: 'Older', slug: 'older') } }
  let!(:newest) { travel_to(first_day) { publish_post(title: 'Newest', slug: 'newest') } }

  def app
    CMS
  end

  def built(relative)
    File.read(File.join(V7CMS::StaticSite.root, relative))
  end

  def dynamic(path)
    env 'rack.session', {}
    get path, {}, { 'HTTP_HOST' => 'elsewhere.test' }
    last_response.body
  end

  def rss_time(body = built('feed/rss.built'))
    Time.rfc2822(body[%r{<lastBuildDate>(.*?)</lastBuildDate>}, 1])
  end

  def atom_time(body = built('feed/atom.built'))
    Time.iso8601(body[%r{<feed[^>]*>.*?<updated>(.*?)</updated>}m, 1])
  end

  def feed_time
    expect(atom_time).to eq(rss_time)
    rss_time
  end

  def expect_built_to_match_dynamic
    files.each do |path, relative|
      expect(built(relative)).to eq(dynamic(path)), "expected #{relative} to equal the response for #{path}"
    end
  end

  def publish_post(title:, slug:)
    V7CMS::Post.create!(title: title, slug: slug, content: '<p>Body text</p>').tap(&:publish!)
  end

  before { V7CMS::Setting.instance.update!(site_url: 'https://example.com') }

  after { travel_back }

  it 'starts at the newest published version time' do
    expect(feed_time).to eq(first_day)
    expect_built_to_match_dynamic
  end

  it 'advances when a post is published' do
    travel_to(second_day) { publish_post(title: 'Third', slug: 'third') }

    expect(feed_time).to eq(second_day)
    expect_built_to_match_dynamic
  end

  it 'advances when a post is republished' do
    travel_to(second_day) { older.reload.publish! }

    expect(feed_time).to eq(second_day)
    expect_built_to_match_dynamic
  end

  it 'advances when a post is unpublished' do
    travel_to(second_day) { newest.reload.unpublish! }

    expect(feed_time).to eq(second_day)
    expect_built_to_match_dynamic
  end

  it 'advances when a published post is deleted' do
    travel_to(second_day) { newest.reload.destroy! }

    expect(feed_time).to eq(second_day)
    expect_built_to_match_dynamic
  end

  it 'advances when the slug of a published post changes' do
    travel_to(second_day) { older.reload.update!(slug: 'renamed') }

    expect(feed_time).to eq(second_day)
    expect_built_to_match_dynamic
  end

  it 'advances when the settings change' do
    travel_to(second_day) { V7CMS::Setting.instance.update!(site_title: 'Renamed Site') }

    expect(feed_time).to eq(second_day)
    expect_built_to_match_dynamic
  end

  it 'does not change when a published post gets a saved draft edit' do
    before = [built('feed/rss.built'), built('feed/atom.built'), built('sitemap.built')]

    travel_to(second_day) { newest.reload.update!(title: 'Draft only title', content: '<p>Draft</p>') }

    expect([built('feed/rss.built'), built('feed/atom.built'), built('sitemap.built')]).to eq(before)
    expect_built_to_match_dynamic
  end

  it 'does not change when a draft post is saved, renamed or deleted' do
    draft = V7CMS::Post.create!(title: 'Draft', slug: 'draft-post', content: '<p>x</p>')
    before = built('feed/rss.built')

    travel_to(second_day) do
      draft.update!(title: 'Draft again', slug: 'draft-renamed')
      draft.destroy!
    end

    expect(built('feed/rss.built')).to eq(before)
  end

  it 'never moves backwards, even when the clock does' do
    travel_to(third_day) { newest.reload.unpublish! }
    expect(feed_time).to eq(third_day)

    travel_to(second_day) { older.reload.destroy! }

    expect(feed_time).to be >= third_day
    expect_built_to_match_dynamic
  end

  it 'does not move when a change is rolled back' do
    before = built('feed/rss.built')
    stamp = V7CMS::Setting.first.feeds_changed_at

    travel_to(second_day) do
      V7CMS::Post.transaction do
        newest.reload.unpublish!
        raise ActiveRecord::Rollback
      end
    end

    expect(V7CMS::Setting.first.feeds_changed_at).to eq(stamp)
    expect(built('feed/rss.built')).to eq(before)
    expect(feed_time).to eq(first_day)
  end

  it 'reads the stamp fresh when the cached settings row is stale' do
    V7CMS::Setting.instance
    V7CMS::Setting.where.not(id: nil).update_all(feeds_changed_at: third_day)

    expect(rss_time(V7CMS::FeedGenerator.new(base_url: 'https://example.com').generate_rss)).to eq(third_day)
    expect(atom_time(V7CMS::FeedGenerator.new(base_url: 'https://example.com').generate_atom)).to eq(third_day)
  end

  it 'does not change the settings updated_at or rebuild when the stamp is written' do
    updated_at = V7CMS::Setting.first.updated_at

    travel_to(second_day) { older.reload.unpublish! }

    expect(V7CMS::Setting.first.updated_at).to eq(updated_at)
  end

  it 'works before the column exists' do
    allow(V7CMS::Setting).to receive(:feeds_changed_at_column?).and_return(false)

    travel_to(second_day) { newest.reload.unpublish! }

    expect(rss_time(V7CMS::FeedGenerator.new(base_url: 'https://example.com').generate_rss)).to be_a(Time)
  end
end

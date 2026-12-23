require_relative '../spec_helper'
require 'nokogiri'

RSpec.describe FeedGenerator do
  let!(:setting) do
    Setting.instance.tap do |s|
      s.update!(
        site_title: 'Test Blog',
        meta_description: 'A test blog for RSS feeds',
        site_author: 'Test Author'
      )
    end
  end

  let!(:posts) do
    3.times.map do |i|
      post = Post.create!(
        title: "Test Post #{i + 1}",
        slug: "test-post-#{i + 1}",
        content: "<p>This is test post #{i + 1} content.</p>",
        status: 'ready',
        created_at: Time.now - (i * 3600) # Stagger creation times
      )
      post.publish!
      post
    end
  end

  describe '#generate_rss' do
    it 'generates valid XML' do
      rss = FeedGenerator.generate_rss
      expect { Nokogiri::XML(rss) { |config| config.strict } }.not_to raise_error
    end

    it 'includes RSS 2.0 declaration' do
      rss = FeedGenerator.generate_rss
      expect(rss).to include('<rss version="2.0"')
    end

    it 'includes Atom namespace' do
      rss = FeedGenerator.generate_rss
      expect(rss).to include('xmlns:atom="http://www.w3.org/2005/Atom"')
    end

    it 'includes channel title from settings' do
      rss = FeedGenerator.generate_rss
      doc = Nokogiri::XML(rss)
      title = doc.at_xpath('//channel/title').text
      expect(title).to eq('Test Blog')
    end

    it 'includes channel description from settings' do
      rss = FeedGenerator.generate_rss
      doc = Nokogiri::XML(rss)
      description = doc.at_xpath('//channel/description').text
      expect(description).to eq('A test blog for RSS feeds')
    end

    it 'includes channel link' do
      rss = FeedGenerator.generate_rss
      doc = Nokogiri::XML(rss)
      link = doc.at_xpath('//channel/link').text
      expect(link).to include('http')
    end

    it 'includes language tag' do
      rss = FeedGenerator.generate_rss
      doc = Nokogiri::XML(rss)
      language = doc.at_xpath('//channel/language').text
      expect(language).to eq('en-us')
    end

    it 'includes lastBuildDate' do
      rss = FeedGenerator.generate_rss
      doc = Nokogiri::XML(rss)
      last_build_date = doc.at_xpath('//channel/lastBuildDate')
      expect(last_build_date).not_to be_nil
    end

    it 'includes atom:link for self-reference' do
      rss = FeedGenerator.generate_rss
      doc = Nokogiri::XML(rss)
      atom_link = doc.at_xpath('//channel/atom:link[@rel="self"]', 'atom' => 'http://www.w3.org/2005/Atom')
      expect(atom_link).not_to be_nil
      expect(atom_link['type']).to eq('application/rss+xml')
    end

    it 'includes items for published posts' do
      rss = FeedGenerator.generate_rss
      doc = Nokogiri::XML(rss)
      items = doc.xpath('//item')
      expect(items.count).to eq(3)
    end

    it 'includes item title' do
      rss = FeedGenerator.generate_rss
      doc = Nokogiri::XML(rss)
      first_item_title = doc.xpath('//item/title').first.text
      expect(first_item_title).to eq('Test Post 1')
    end

    it 'includes item link' do
      rss = FeedGenerator.generate_rss
      doc = Nokogiri::XML(rss)
      first_item_link = doc.xpath('//item/link').first.text
      expect(first_item_link).to include('/posts/test-post-1')
    end

    it 'includes item description with HTML content' do
      rss = FeedGenerator.generate_rss
      doc = Nokogiri::XML(rss)
      first_item_description = doc.xpath('//item/description').first.text
      expect(first_item_description).to include('This is test post 1 content')
    end

    it 'includes item pubDate in RFC 822 format' do
      rss = FeedGenerator.generate_rss
      doc = Nokogiri::XML(rss)
      first_item_pub_date = doc.xpath('//item/pubDate').first.text
      expect(first_item_pub_date).to match(/\w{3}, \d{2} \w{3} \d{4}/)
    end

    it 'includes item guid' do
      rss = FeedGenerator.generate_rss
      doc = Nokogiri::XML(rss)
      first_item_guid = doc.xpath('//item/guid').first.text
      expect(first_item_guid).to include('/posts/test-post-1')
    end

    it 'marks guid as permalink' do
      rss = FeedGenerator.generate_rss
      doc = Nokogiri::XML(rss)
      first_item_guid_node = doc.xpath('//item/guid').first
      expect(first_item_guid_node['isPermaLink']).to eq('true')
    end

    it 'only includes published posts' do
      draft = Post.create!(
        title: 'Draft Post',
        slug: 'draft-post',
        content: '<p>Draft content</p>',
        status: 'draft'
      )

      rss = FeedGenerator.generate_rss
      expect(rss).not_to include('Draft Post')
    end

    it 'limits to most recent 20 posts' do
      # Create 25 posts (we already have 3)
      22.times do |i|
        post = Post.create!(
          title: "Extra Post #{i}",
          slug: "extra-post-#{i}",
          content: '<p>Extra content</p>',
          status: 'ready'
        )
        post.publish!
      end

      rss = FeedGenerator.generate_rss
      doc = Nokogiri::XML(rss)
      items = doc.xpath('//item')
      expect(items.count).to eq(20)
    end
  end

  describe '#generate_atom' do
    it 'generates valid XML' do
      atom = FeedGenerator.generate_atom
      expect { Nokogiri::XML(atom) { |config| config.strict } }.not_to raise_error
    end

    it 'includes Atom namespace' do
      atom = FeedGenerator.generate_atom
      expect(atom).to include('xmlns="http://www.w3.org/2005/Atom"')
    end

    it 'includes feed title from settings' do
      atom = FeedGenerator.generate_atom
      doc = Nokogiri::XML(atom)
      title = doc.at_xpath('//xmlns:feed/xmlns:title', 'xmlns' => 'http://www.w3.org/2005/Atom').text
      expect(title).to eq('Test Blog')
    end

    it 'includes feed subtitle from settings' do
      atom = FeedGenerator.generate_atom
      doc = Nokogiri::XML(atom)
      subtitle = doc.at_xpath('//xmlns:feed/xmlns:subtitle', 'xmlns' => 'http://www.w3.org/2005/Atom').text
      expect(subtitle).to eq('A test blog for RSS feeds')
    end

    it 'includes feed link' do
      atom = FeedGenerator.generate_atom
      doc = Nokogiri::XML(atom)
      link = doc.at_xpath('//xmlns:feed/xmlns:link[not(@rel="self")]', 'xmlns' => 'http://www.w3.org/2005/Atom')
      expect(link['href']).to include('http')
    end

    it 'includes self link' do
      atom = FeedGenerator.generate_atom
      doc = Nokogiri::XML(atom)
      self_link = doc.at_xpath('//xmlns:feed/xmlns:link[@rel="self"]', 'xmlns' => 'http://www.w3.org/2005/Atom')
      expect(self_link['href']).to include('/feed/atom')
    end

    it 'includes feed id' do
      atom = FeedGenerator.generate_atom
      doc = Nokogiri::XML(atom)
      feed_id = doc.at_xpath('//xmlns:feed/xmlns:id', 'xmlns' => 'http://www.w3.org/2005/Atom')
      expect(feed_id).not_to be_nil
    end

    it 'includes feed updated timestamp in ISO 8601 format' do
      atom = FeedGenerator.generate_atom
      doc = Nokogiri::XML(atom)
      updated = doc.at_xpath('//xmlns:feed/xmlns:updated', 'xmlns' => 'http://www.w3.org/2005/Atom').text
      expect(updated).to match(/\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}/)
    end

    it 'includes author when site_author is present' do
      atom = FeedGenerator.generate_atom
      doc = Nokogiri::XML(atom)
      author_name = doc.at_xpath('//xmlns:feed/xmlns:author/xmlns:name', 'xmlns' => 'http://www.w3.org/2005/Atom').text
      expect(author_name).to eq('Test Author')
    end

    it 'includes entries for published posts' do
      atom = FeedGenerator.generate_atom
      doc = Nokogiri::XML(atom)
      entries = doc.xpath('//xmlns:entry', 'xmlns' => 'http://www.w3.org/2005/Atom')
      expect(entries.count).to eq(3)
    end

    it 'includes entry title' do
      atom = FeedGenerator.generate_atom
      doc = Nokogiri::XML(atom)
      first_entry_title = doc.xpath('//xmlns:entry/xmlns:title', 'xmlns' => 'http://www.w3.org/2005/Atom').first.text
      expect(first_entry_title).to eq('Test Post 1')
    end

    it 'includes entry link' do
      atom = FeedGenerator.generate_atom
      doc = Nokogiri::XML(atom)
      first_entry_link = doc.xpath('//xmlns:entry/xmlns:link', 'xmlns' => 'http://www.w3.org/2005/Atom').first
      expect(first_entry_link['href']).to include('/posts/test-post-1')
    end

    it 'includes entry id' do
      atom = FeedGenerator.generate_atom
      doc = Nokogiri::XML(atom)
      first_entry_id = doc.xpath('//xmlns:entry/xmlns:id', 'xmlns' => 'http://www.w3.org/2005/Atom').first.text
      expect(first_entry_id).to include('/posts/test-post-1')
    end

    it 'includes entry published timestamp in ISO 8601 format' do
      atom = FeedGenerator.generate_atom
      doc = Nokogiri::XML(atom)
      first_entry_published = doc.xpath('//xmlns:entry/xmlns:published', 'xmlns' => 'http://www.w3.org/2005/Atom').first.text
      expect(first_entry_published).to match(/\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}/)
    end

    it 'includes entry updated timestamp in ISO 8601 format' do
      atom = FeedGenerator.generate_atom
      doc = Nokogiri::XML(atom)
      first_entry_updated = doc.xpath('//xmlns:entry/xmlns:updated', 'xmlns' => 'http://www.w3.org/2005/Atom').first.text
      expect(first_entry_updated).to match(/\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}/)
    end

    it 'includes entry content with HTML' do
      atom = FeedGenerator.generate_atom
      doc = Nokogiri::XML(atom)
      first_entry_content = doc.xpath('//xmlns:entry/xmlns:content', 'xmlns' => 'http://www.w3.org/2005/Atom').first
      expect(first_entry_content.text).to include('This is test post 1 content')
      expect(first_entry_content['type']).to eq('html')
    end
  end

  describe '.generate_rss' do
    it 'returns RSS XML string' do
      rss = FeedGenerator.generate_rss
      expect(rss).to be_a(String)
      expect(rss).to include('<rss version="2.0"')
    end
  end

  describe '.generate_atom' do
    it 'returns Atom XML string' do
      atom = FeedGenerator.generate_atom
      expect(atom).to be_a(String)
      expect(atom).to include('xmlns="http://www.w3.org/2005/Atom"')
    end
  end

  describe 'published versions' do
    let(:atom_ns) { { 'xmlns' => 'http://www.w3.org/2005/Atom' } }
    let(:post) { posts.first }

    def rss_doc(**args)
      Nokogiri::XML(FeedGenerator.new(**args).generate_rss)
    end

    def atom_doc(**args)
      Nokogiri::XML(FeedGenerator.new(**args).generate_atom)
    end

    it 'does not show a saved draft of a published post in either feed' do
      rss_before = FeedGenerator.new(base_url: 'https://example.com').generate_rss
      atom_before = FeedGenerator.new(base_url: 'https://example.com').generate_atom

      post.update!(title: 'Draft Title', content: '<p>Draft body</p>')

      rss_after = FeedGenerator.new(base_url: 'https://example.com').generate_rss
      atom_after = FeedGenerator.new(base_url: 'https://example.com').generate_atom
      expect(rss_after).to eq(rss_before)
      expect(atom_after).to eq(atom_before)
      expect(rss_after + atom_after).not_to include('Draft Title', 'Draft body')
    end

    it 'shows the new title and content once the edit is published' do
      post.update!(title: 'Fresh Title', content: '<p>Fresh body</p>')
      post.publish!

      expect(rss_doc.xpath('//item/title').first.text).to eq('Fresh Title')
      expect(atom_doc.xpath('//xmlns:entry/xmlns:content', atom_ns).first.text).to include('Fresh body')
    end

    it 'uses the published version time for each entry and for the Atom feed' do
      post.update!(title: 'Edited')
      published_at = Time.utc(2030, 1, 2, 3, 4, 5)
      version = Post.find(post.id).tap(&:publish!).published_version
      version.update_columns(created_at: published_at)

      entries = atom_doc.xpath('//xmlns:entry', atom_ns)
      entry = entries.find { |e| e.at_xpath('xmlns:title', atom_ns).text == 'Edited' }
      expect(entry.at_xpath('xmlns:updated', atom_ns).text).to eq(published_at.iso8601)
      expect(entry.at_xpath('xmlns:published', atom_ns).text).to eq(post.reload.created_at.iso8601)
      expect(atom_doc.at_xpath('//xmlns:feed/xmlns:updated', atom_ns).text).to eq(published_at.iso8601)

      item = rss_doc.xpath('//item').find { |i| i.at_xpath('title').text == 'Edited' }
      expect(item.at_xpath('pubDate').text).to eq(post.created_at.rfc822)
      expect(rss_doc.at_xpath('//channel/lastBuildDate').text).to eq(published_at.rfc822)
    end

    it 'does not change the Atom feed time when a draft is saved' do
      before = atom_doc.at_xpath('//xmlns:feed/xmlns:updated', atom_ns).text
      post.update!(title: 'Draft Title')
      expect(atom_doc.at_xpath('//xmlns:feed/xmlns:updated', atom_ns).text).to eq(before)
    end

    it 'does not load published versions one post at a time' do
      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?('content_versions') }
      ActiveSupport::Notifications.subscribed(callback, 'sql.active_record') do
        FeedGenerator.new.generate_rss
        FeedGenerator.new.generate_atom
      end
      expect(queries.size).to be <= 2
    end
  end

  describe 'base URL' do
    it 'uses the stored site URL for every link, whatever host the request has' do
      setting.update!(site_url: 'https://example.com')
      get '/feed/rss', {}, { 'HTTP_HOST' => 'other.test' }
      expect(last_response.body).to include('https://example.com/posts/test-post-1', 'https://example.com/feed/rss')
      expect(last_response.body).not_to include('other.test')

      get '/feed/atom', {}, { 'HTTP_HOST' => 'other.test' }
      expect(last_response.body).to include('https://example.com/posts/test-post-1', 'https://example.com/feed/atom')
      expect(last_response.body).not_to include('other.test')
    end

    it 'uses the request host when no site URL is stored' do
      get '/feed/rss', {}, { 'HTTP_HOST' => 'other.test' }
      expect(last_response.body).to include('http://other.test/posts/test-post-1')

      get '/feed/atom', {}, { 'HTTP_HOST' => 'other.test' }
      expect(last_response.body).to include('http://other.test/posts/test-post-1')
    end
  end

  describe 'static feed files' do
    it 'are not written when a published post or the settings are saved' do
      # Spy on the writes instead of checking the files, so feeds left in a
      # checkout from an older version cannot affect the result.
      allow(File).to receive(:write).and_call_original
      expect(File).not_to receive(:write).with(a_string_ending_with('feed.xml'), any_args)
      expect(File).not_to receive(:write).with(a_string_ending_with('atom.xml'), any_args)

      post = Post.create!(title: 'Static Check', slug: 'static-check', content: '<p>Body</p>', status: 'ready')
      post.publish!
      post.update!(title: 'Static Check Updated')
      setting.update!(site_title: 'Another Title')
    end

    it 'are no longer generated by FeedGenerator' do
      expect(FeedGenerator).not_to respond_to(:write_feeds)
      expect(FeedGenerator.new).not_to respond_to(:write_feeds)
    end
  end
end

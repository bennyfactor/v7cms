require_relative '../spec_helper'
require 'nokogiri'

RSpec.describe SitemapGenerator do
  let(:ns) { { 's' => 'http://www.sitemaps.org/schemas/sitemap/0.9' } }

  def publish_post(slug, title: slug)
    Post.create!(title: title, slug: slug, content: '<p>x</p>').tap(&:publish!)
  end

  def doc(base_url = 'https://example.com')
    Nokogiri::XML(described_class.new(base_url: base_url).generate, &:strict)
  end

  def locs
    doc.xpath('//s:url/s:loc', ns).map(&:text)
  end

  it 'is a sitemaps.org 0.9 urlset' do
    expect(doc.root.name).to eq('urlset')
    expect(doc.root.namespace.href).to eq('http://www.sitemaps.org/schemas/sitemap/0.9')
    expect(described_class.new(base_url: 'https://example.com').generate).to start_with('<?xml version="1.0" encoding="UTF-8"?>')
  end

  it 'lists only the home page for an empty site, without lastmod' do
    expect(locs).to eq(['https://example.com/'])
    expect(doc.xpath('//s:url/s:lastmod', ns)).to be_empty
  end

  it 'lists home, posts by slug, then pages by full path' do
    publish_post('zebra')
    publish_post('apple')
    Post.create!(title: 'Draft', slug: 'draft', content: 'x')
    parent = Page.create!(title: 'Parent', slug: 'parent', content: 'x').tap(&:publish!)
    Page.create!(title: 'Child', slug: 'child', content: 'x', parent: parent).tap(&:publish!)
    Page.create!(title: 'About', slug: 'about', content: 'x').tap(&:publish!)
    Page.create!(title: 'Hidden', slug: 'hidden', content: 'x')

    expect(locs).to eq(%w[
                         https://example.com/
                         https://example.com/posts/apple
                         https://example.com/posts/zebra
                         https://example.com/pages/about
                         https://example.com/pages/parent
                         https://example.com/pages/parent/child
                       ])
  end

  it 'uses the published version time as a W3C date-time lastmod for posts and pages' do
    post = publish_post('timed')
    page = Page.create!(title: 'Timed', slug: 'timed-page', content: 'x').tap(&:publish!)
    post.published_version.update_columns(created_at: Time.utc(2030, 1, 2, 3, 4, 5))
    page.published_version.update_columns(created_at: Time.utc(2031, 6, 7, 8, 9, 10))

    urls = doc.xpath('//s:url', ns)
    lastmods = urls.to_h { |u| [u.at_xpath('s:loc', ns).text, u.at_xpath('s:lastmod', ns)&.text] }
    expect(lastmods['https://example.com/']).to be_nil
    expect(lastmods['https://example.com/posts/timed']).to eq('2030-01-02T03:04:05Z')
    expect(lastmods['https://example.com/pages/timed-page']).to eq('2031-06-07T08:09:10Z')
  end

  it 'leaves lastmod out for layout pages, which change when posts do, and keeps it for standard pages' do
    layout = Page.create!(title: 'Blog', slug: 'blog', page_type: 'blog_list').tap(&:publish!)
    standard = Page.create!(title: 'About', slug: 'about', content: 'x').tap(&:publish!)

    expect(layout).to be_uses_layout_template
    urls = doc.xpath('//s:url', ns).to_h { |u| [u.at_xpath('s:loc', ns).text, u.at_xpath('s:lastmod', ns)] }
    expect(urls).to have_key('https://example.com/pages/blog')
    expect(urls['https://example.com/pages/blog']).to be_nil
    expect(urls['https://example.com/pages/about']).not_to be_nil
    expect(standard.published_version.created_at).to be_present
  end

  it 'does not follow a saved draft' do
    post = publish_post('steady')
    before = described_class.new(base_url: 'https://example.com').generate
    post.update!(title: 'Changed draft')

    expect(described_class.new(base_url: 'https://example.com').generate).to eq(before)
  end

  it 'percent-encodes what a URL cannot hold, as the canonical tag and feeds do' do
    publish_post("a&b'c<d>e f\u00e9")

    xml = described_class.new(base_url: 'https://example.com').generate
    expect(xml).to include('https://example.com/posts/a%26b%27c%3Cd%3Ee%20f%C3%A9')
    expect(doc.xpath('//s:url/s:loc', ns).map(&:text)).to include('https://example.com/posts/a%26b%27c%3Cd%3Ee%20f%C3%A9')
  end

  it 'leaves out posts whose slug cannot be addressed, and keeps slugs with spaces, & or non-ASCII characters' do
    ['a/b', '.', '..', 'ok'].each { |slug| publish_post(slug) }
    ['with space', 'x&y', "caf\u00e9"].each { |slug| publish_post(slug) }

    expect(locs).to eq(%w[
                         https://example.com/
                         https://example.com/posts/caf%C3%A9
                         https://example.com/posts/ok
                         https://example.com/posts/with%20space
                         https://example.com/posts/x%26y
                       ])
  end
end

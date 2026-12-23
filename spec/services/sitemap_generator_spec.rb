require_relative '../spec_helper'
require 'nokogiri'

RSpec.describe SitemapGenerator do
  let(:ns) { { 's' => 'http://www.sitemaps.org/schemas/sitemap/0.9' } }

  def publish_post(slug, title: slug)
    Post.create!(title: title, slug: slug, content: '<p>x</p>').tap(&:publish!)
  end

  def doc(base_url = 'https://example.com')
    Nokogiri::XML(described_class.new(base_url: base_url).generate) { |config| config.strict }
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

  it 'does not follow a saved draft' do
    post = publish_post('steady')
    before = described_class.new(base_url: 'https://example.com').generate
    post.update!(title: 'Changed draft')

    expect(described_class.new(base_url: 'https://example.com').generate).to eq(before)
  end

  it 'escapes XML characters and percent-encodes what a URL cannot hold' do
    publish_post("a&b'c<d>e f\u00e9")

    xml = described_class.new(base_url: 'https://example.com').generate
    expect(xml).to include("https://example.com/posts/a&amp;b'c%3Cd%3Ee%20f%C3%A9")
    expect(doc.xpath('//s:url/s:loc', ns).map(&:text)).to include("https://example.com/posts/a&b'c%3Cd%3Ee%20f%C3%A9")
  end
end

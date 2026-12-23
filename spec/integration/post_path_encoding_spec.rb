# frozen_string_literal: true

require 'spec_helper'
require 'nokogiri'

RSpec.describe 'One encoding for post paths', type: :request do
  def app
    CMS
  end

  def dynamic(path)
    env 'rack.session', {}
    get path
    last_response.body
  end

  {
    'a&b' => 'a%26b',
    'a b' => 'a%20b',
    "caf\u00E9" => 'caf%C3%A9',
  }.each do |slug, encoded|
    it "uses #{encoded} for the slug #{slug.inspect} in the canonical tag, sitemap and feeds", :aggregate_failures do
      V7CMS::Setting.instance.update!(site_url: 'https://example.com')
      V7CMS::Post.create!(title: 'Odd', slug: slug, content: '<p>Body</p>').publish!
      url = "https://example.com/posts/#{encoded}"

      canonical = Nokogiri::HTML(dynamic("/posts/#{encoded}")).at('link[rel=canonical]')['href']
      sitemap = Nokogiri::XML(dynamic('/sitemap.xml')).remove_namespaces!.xpath('//url/loc').map(&:text)
      rss = Nokogiri::XML(dynamic('/feed/rss'))
      atom = Nokogiri::XML(dynamic('/feed/atom')).remove_namespaces!

      expect(canonical).to eq(url)
      expect(sitemap).to include(url)
      expect(rss.xpath('//item/link').map(&:text)).to eq([url])
      expect(rss.xpath('//item/guid').map(&:text)).to eq([url])
      expect(atom.xpath('//entry/link/@href').map(&:text)).to eq([url])
      expect(atom.xpath('//entry/id').map(&:text)).to eq([url])
    end
  end
end

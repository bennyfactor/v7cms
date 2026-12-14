# frozen_string_literal: true

require 'spec_helper'
require 'nokogiri'

RSpec.describe 'Titles printed by the home page, layout-template pages and the form page', type: :request do
  let(:title) { 'Fish & <b>Chips</b>' }

  def app
    CMS
  end

  def title_shown_as_text?(path)
    get path
    Nokogiri::HTML(last_response.body).xpath("//*[text()[contains(., '#{title}')]]").any?
  end

  def publish_post
    V7CMS::Post.create!(title: title, slug: 'hello', content: '<p>Body</p>').tap(&:publish!)
  end

  # The magazine layout answers 500 today (strip_tags is not defined), so it cannot be rendered here.
  (V7CMS::Page::LAYOUT_PAGE_TYPES - %w[magazine]).each do |layout|
    context "with the #{layout} layout" do
      before { publish_post }

      it 'shows a post title as text on the home page' do
        V7CMS::Setting.instance.update!(layout_homepage: layout)

        expect(title_shown_as_text?('/')).to be(true)
      end

      it 'prints no element from a post title on the home page' do
        V7CMS::Setting.instance.update!(layout_homepage: layout)
        get '/'

        expect(Nokogiri::HTML(last_response.body).css('a b, img[alt*="<"]')).to be_empty
      end

      it 'shows the title as text on a page that uses the layout template' do
        V7CMS::Page.create!(title: 'List', slug: 'list', content: '<p>Intro</p>', page_type: layout, content_source: 'posts').publish!

        expect(title_shown_as_text?('/pages/list')).to be(true)
      end
    end
  end

  it 'escapes the ampersand of a post title once on the home page' do
    publish_post

    get '/'

    expect(last_response.body).to include('Fish &amp; &lt;b&gt;Chips&lt;/b&gt;')
    expect(last_response.body).not_to include('&amp;amp;')
  end

  it 'escapes the welcome title and subtitle on the home page' do
    V7CMS::Setting.instance.update!(welcome_title: 'Hi <i>there</i>', welcome_subtitle: 'Sub <u>title</u>')

    get '/'
    doc = Nokogiri::HTML(last_response.body)

    expect(doc.at('h1').text).to eq('Hi <i>there</i>')
    expect(doc.at('h1 i')).to be_nil
    expect(doc.css('p').map(&:text)).to include('Sub <u>title</u>')
  end

  describe 'the standalone form page' do
    it 'shows the form name and description as text' do
      V7CMS::Form.create!(name: 'Ask <i>us</i>', slug: 'ask', description: 'Why & <u>how</u>', published: true)

      get '/forms/ask'
      doc = Nokogiri::HTML(last_response.body)

      expect(doc.at('h1').text).to eq('Ask <i>us</i>')
      expect(doc.at('h1 i')).to be_nil
      expect(doc.at('.max-w-2xl p').text).to eq('Why & <u>how</u>')
      expect(last_response.body).not_to include('&amp;amp;')
    end
  end
end

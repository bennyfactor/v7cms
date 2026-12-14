# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Plain text printed into the public pages', type: :request do
  def app
    CMS
  end

  let(:hostile_content) do
    '<p>Fish &amp; chips &lt;script&gt;alert(1)&lt;/script&gt; <img src=x onerror=alert(2)</p>'
  end

  it 'escapes the footer text' do
    V7CMS::Setting.instance.update!(footer_text: '<b>x</b> & co')

    get '/'

    expect(last_response.body).to include('&lt;b&gt;x&lt;/b&gt; &amp; co')
    expect(last_response.body).not_to include('<b>x</b>')
  end

  (V7CMS::Page::LAYOUT_PAGE_TYPES - ['portfolio']).each do |layout|
    it "prints the #{layout} layout's excerpts as escaped text" do
      V7CMS::Setting.instance.update!(layout_homepage: layout)
      4.times { |n| V7CMS::Post.create!(title: "Post #{n}", slug: "post-#{n}", content: hostile_content).publish! }

      get '/'

      expect(last_response.status).to eq(200)
      expect(last_response.body).to include('Fish &amp; chips')
      expect(last_response.body).not_to include('<script>alert(1)')
      expect(last_response.body).not_to include('<img src=x')
    end

    it "escapes a bare ampersand in the #{layout} layout's excerpts" do
      V7CMS::Setting.instance.update!(layout_homepage: layout)
      4.times { |n| V7CMS::Post.create!(title: "Post #{n}", slug: "post-#{n}", content: '<p>Tom & Jerry</p>').publish! }

      get '/'

      expect(last_response.body).to include('Tom &amp; Jerry')
      expect(last_response.body).not_to include('Tom & Jerry')
    end

    it "keeps words apart across paragraphs and line breaks in the #{layout} layout's excerpts" do
      V7CMS::Setting.instance.update!(layout_homepage: layout)
      content = '<p>One</p><p>Two<br>Three</p><ul><li>Four</li><li>Fi<em>v</em>e</li></ul>'
      4.times { |n| V7CMS::Post.create!(title: "Post #{n}", slug: "post-#{n}", content: content).publish! }

      get '/'

      expect(last_response.body).to include('One Two Three Four Five')
    end
  end

  describe 'a date format setting that contains markup' do
    before { V7CMS::Setting.instance.update!(date_format: '%Y <i>x</i>') }

    it 'is escaped on a post' do
      V7CMS::Post.create!(title: 'P', slug: 'p', content: '<p>Body</p>').publish!

      get '/posts/p'

      expect(last_response.body).to include('&lt;i&gt;x&lt;/i&gt;')
      expect(last_response.body).not_to include('<i>x</i>')
    end

    it 'is escaped on a page' do
      V7CMS::Page.create!(title: 'Q', slug: 'q', content: '<p>Body</p>').publish!

      get '/pages/q'

      expect(last_response.body).to include('&lt;i&gt;x&lt;/i&gt;')
      expect(last_response.body).not_to include('<i>x</i>')
    end

    it 'is escaped on the home page' do
      V7CMS::Post.create!(title: 'P', slug: 'p', content: '<p>Body</p>').publish!

      get '/'

      expect(last_response.body).not_to include('<i>x</i>')
    end
  end

  describe 'child page excerpts in the portfolio layout' do
    it 'prints the excerpt as escaped text' do
      parent = V7CMS::Page.create!(title: 'Work', slug: 'work', content: '<p>Intro</p>', page_type: 'portfolio', content_source: 'children')
      parent.publish!
      child = V7CMS::Page.create!(title: 'Piece', slug: 'piece', parent: parent, content: '<p>Fish &amp; chips &lt;script&gt;alert(1)&lt;/script&gt; <img src=x onerror=alert(2)</p>')
      child.publish!

      get '/pages/work'

      expect(last_response.body).to include('Fish &amp; chips')
      expect(last_response.body).not_to include('<script>alert(1)')
      expect(last_response.body).not_to include('<img src=x')
    end
  end

  # Tripwire, not a behaviour test: there is no JavaScript runner in this repo.
  describe 'comments.js source' do
    let(:source) { File.read(File.expand_path('../../lib/v7cms/public/js/comments.js', __dir__)) }

    it 'escapes quotes as well as angle brackets and ampersands, without the DOM' do
      body = source[/function escapeHtml\(text\) \{.*?\n\}/m]

      expect(body).to include(".replace(/\"/g, '&quot;')")
      expect(body).to include(".replace(/'/g, '&#39;')")
      expect(body).to include(".replace(/&/g, '&amp;')")
      expect(body).not_to include('innerHTML')
    end

    it 'only links the author when the address starts with http:// or https://' do
      expect(source).to include('if (/^https?:\/\//i.test(String(comment.author_url')
    end
  end
end

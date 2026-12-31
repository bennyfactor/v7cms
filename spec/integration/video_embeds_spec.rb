# frozen_string_literal: true

require 'spec_helper'
require 'nokogiri'

RSpec.describe 'Video embeds', type: :request do
  let(:player) do
    '<iframe class="ql-video" frameborder="0" allowfullscreen="true" src="https://www.youtube.com/embed/abc123"></iframe>'
  end

  def app
    CMS
  end

  describe 'the admin editors' do
    let(:script) { File.read(File.expand_path('../../lib/v7cms/public/js/admin.js', __dir__)) }

    # Without the button, the only thing a writer can do is paste the player's
    # HTML, which the editor stores as visible text.
    it 'offer a video button in the post editor and in the page editor' do
      toolbars = script.scan(/toolbar: \[.*?\n {12}\]/m)

      expect(toolbars.map { |toolbar| toolbar.include?("'video'") }).to eq([true, true])
    end

    # getText() leaves embeds out, so a post that is only a video has no text.
    it 'accept content that is only a picture or a video' do
      checks = script.scan(/if \(!text && !this\.quill(?:Page)?Instance\.root\.querySelector\('img, iframe'\)\)/)

      expect(checks.length).to eq(2)
    end
  end

  describe 'a published post with a player in it' do
    before { V7CMS::Post.create!(title: 'Clips', slug: 'clips', content: "<p>Before</p>#{player}<p>After</p>").publish! }

    let(:page) do
      get '/posts/clips'
      Nokogiri::HTML(last_response.body)
    end

    it 'keeps the player as an element, not as text, and loads it lazily' do
      frame = page.at('.prose iframe.ql-video')

      expect(frame && [frame['src'], frame['loading']]).to eq(['https://www.youtube.com/embed/abc123', 'lazy'])
    end

    it 'styles the player to fill its column at 16:9, whichever layout prints it' do
      styles = page.css('style').map(&:text).join

      rule = styles[/^\s*iframe\.ql-video\s*\{([^}]*)\}/m, 1].to_s

      expect(rule).to include('width: 100%;').and include('aspect-ratio: 16 / 9;')
    end
  end
end

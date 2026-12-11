# frozen_string_literal: true

require 'spec_helper'

RSpec.describe V7CMS::StaticSite do
  let(:root) { described_class.root }

  def built?(relative)
    File.exist?(File.join(root, relative))
  end

  describe '.build' do
    it 'writes a file identical to the dynamic response' do
      V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: '<p>Body</p>').publish!
      FileUtils.rm_rf(File.join(root, 'posts'))

      result = described_class.build(['/posts/hello'])
      get '/posts/hello'

      expect(result[:built]).to eq(['/posts/hello'])
      expect(File.read(File.join(root, 'posts/hello/index.html'))).to eq(last_response.body)
    end

    it 'removes the file when the path no longer renders' do
      V7CMS::StaticSite::Writer.write('posts/gone/index.html', 'stale')

      result = described_class.build(['/posts/gone'])

      expect(result[:removed]).to eq(['/posts/gone'])
      expect(built?('posts/gone/index.html')).to be(false)
    end

    it 'ignores paths the manifest does not map' do
      expect(described_class.build(['/feed/rss'])).to eq(built: [], removed: [], failed: [])
    end

    it 'records a failure and keeps going when rendering raises' do
      V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x').publish!
      allow(V7CMS::StaticSite::Renderer).to receive(:render).and_call_original
      allow(V7CMS::StaticSite::Renderer).to receive(:render).with('/posts/boom').and_raise('boom')

      result = described_class.build(['/posts/boom', '/posts/hello'])

      expect(result[:failed]).to eq(['/posts/boom'])
      expect(result[:built]).to eq(['/posts/hello'])
    end

    it 'does not write a file for a server error' do
      allow(V7CMS::StaticSite::Renderer).to receive(:render)
        .and_return(V7CMS::StaticSite::Renderer::Result.new(500, 'oops', 'text/html'))

      result = described_class.build(['/posts/hello'])

      expect(result[:failed]).to eq(['/posts/hello'])
      expect(built?('posts/hello/index.html')).to be(false)
    end
  end

  describe '.build_all' do
    it 'builds every manifest path and prunes files that belong to nothing' do
      V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x').publish!
      V7CMS::StaticSite::Writer.write('posts/old-slug/index.html', 'stale')
      V7CMS::StaticSite::Writer.write('pages/deleted/index.html', 'stale')
      V7CMS::StaticSite::Writer.write('css/theme.css', 'not ours')

      result = described_class.build_all

      expect(built?('posts/hello/index.html')).to be(true)
      expect(built?('posts/old-slug/index.html')).to be(false)
      expect(built?('pages/deleted/index.html')).to be(false)
      expect(built?('css/theme.css')).to be(true)
      expect(result[:removed]).to include('posts/old-slug/index.html', 'pages/deleted/index.html')
    end
  end
end

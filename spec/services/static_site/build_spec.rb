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

    it 'does not bake unsaved values on the cached Setting into a file' do
      V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x').publish!
      V7CMS::Setting.instance.site_title = 'UNSAVED'

      described_class.build(['/posts/hello'])

      expect(File.read(File.join(root, 'posts/hello/index.html'))).not_to include('UNSAVED')
    end

    it 'does not bake unsaved values on the cached Setting into a full build' do
      V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x').publish!
      V7CMS::Setting.instance.site_title = 'UNSAVED'

      described_class.build_all

      expect(File.read(File.join(root, 'posts/hello/index.html'))).not_to include('UNSAVED')
    end

    context 'when the app answers with a redirect or a gone status' do
      before do
        V7CMS::Setting.instance.update!(reserved_redirect_paths: '/admin')
        V7CMS::Redirect.create!(short_path: '/posts/old', target_path: '/posts/new')
      end

      it 'removes the old file for a redirected post path instead of failing' do
        V7CMS::StaticSite::Writer.write('posts/old/index.html', 'stale')

        result = described_class.build(['/posts/old'])

        expect(result).to eq(built: [], removed: ['/posts/old'], failed: [])
        expect(built?('posts/old/index.html')).to be(false)
      end

      [301, 302, 307, 308, 410].each do |status|
        it "treats a #{status} like a missing post" do
          V7CMS::StaticSite::Writer.write('posts/hello/index.html', 'stale')
          allow(V7CMS::StaticSite::Renderer).to receive(:render)
            .and_return(V7CMS::StaticSite::Renderer::Result.new(status, '', 'text/html'))

          result = described_class.build(['/posts/hello'])

          expect(result[:removed]).to eq(['/posts/hello'])
          expect(built?('posts/hello/index.html')).to be(false)
        end
      end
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
    let(:renderer) { V7CMS::StaticSite::Renderer }
    let(:writer) { V7CMS::StaticSite::Writer }

    it 'builds every manifest path and prunes files that belong to nothing' do
      V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x').publish!
      V7CMS::Page.create!(title: 'Live', slug: 'live', content: 'x').publish!
      writer.write('posts/old-slug/index.html', 'stale')
      writer.write('pages/deleted/index.html', 'stale')
      writer.write('pages/a/b/index.html', 'stale')
      FileUtils.mkdir_p(File.join(described_class.root, 'css'))
      File.write(File.join(described_class.root, 'css/theme.css'), 'not ours')

      result = described_class.build_all

      survivors = %w[posts/hello/index.html pages/live/index.html css/theme.css].select { |f| built?(f) }
      expect(survivors).to eq(%w[posts/hello/index.html pages/live/index.html css/theme.css])
      expect(result[:removed]).to contain_exactly('posts/old-slug/index.html', 'pages/deleted/index.html',
                                                  'pages/a/b/index.html')
    end

    it 'keeps the file of a nested live page' do
      parent = V7CMS::Page.create!(title: 'Parent', slug: 'parent', content: 'x')
      parent.publish!
      child = V7CMS::Page.create!(title: 'Child', slug: 'child', content: 'x', parent: parent)
      child.publish!
      writer.write('pages/other/deep/index.html', 'stale')

      described_class.build_all

      expect(built?("pages/#{child.full_slug_path}/index.html")).to be(true)
      expect(built?('pages/other/deep/index.html')).to be(false)
    end

    it 'keeps going and reports the file when a prune fails' do
      writer.write('posts/stale-a/index.html', 'stale')
      writer.write('posts/stale-b/index.html', 'stale')
      allow(writer).to receive(:delete).and_call_original
      allow(writer).to receive(:delete).with('posts/stale-a/index.html').and_raise(writer::UnsafePath, 'nope')

      result = nil
      expect { result = described_class.build_all }.not_to raise_error

      expect(built?('posts/stale-b/index.html')).to be(false)
      expect(built?('posts/stale-a/index.html')).to be(true)
      expect(result[:failed]).to include('posts/stale-a/index.html')
      expect(result[:removed]).to include('posts/stale-b/index.html')
    end

    it 'keeps the existing file of a live post whose render raises' do
      V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x').publish!
      writer.write('posts/hello/index.html', 'old content')
      allow(renderer).to receive(:render).and_call_original
      allow(renderer).to receive(:render).with('/posts/hello').and_raise('boom')

      result = described_class.build_all

      expect(File.read(File.join(root, 'posts/hello/index.html'))).to eq('old content')
      expect(result[:failed]).to include('/posts/hello')
    end

    it 'keeps the existing file of a live post whose render answers 500' do
      V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x').publish!
      writer.write('posts/hello/index.html', 'old content')
      allow(renderer).to receive(:render).and_call_original
      allow(renderer).to receive(:render).with('/posts/hello')
                                         .and_return(renderer::Result.new(500, 'oops', 'text/html'))

      result = described_class.build_all

      expect(File.read(File.join(root, 'posts/hello/index.html'))).to eq('old content')
      expect(result[:failed]).to include('/posts/hello')
    end

    it 'does not prune a file written by another build while this one is running' do
      V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x').publish!
      allow(renderer).to receive(:render).and_wrap_original do |original, path|
        writer.write('posts/just-published/index.html', 'fresh')
        original.call(path)
      end

      described_class.build_all

      expect(built?('posts/just-published/index.html')).to be(true)
    end

    it 'prunes when the root path contains glob metacharacters' do
      original_root = described_class.root
      odd_root = File.join(original_root, 'odd[x]')
      FileUtils.mkdir_p(odd_root)
      described_class.root = odd_root
      writer.write('posts/stale/index.html', 'stale')

      result = described_class.build_all

      expect(File.exist?(File.join(odd_root, 'posts/stale/index.html'))).to be(false)
      expect(result[:removed]).to include('posts/stale/index.html')
    ensure
      described_class.root = original_root
      FileUtils.rm_rf(odd_root) if odd_root
    end
  end
end

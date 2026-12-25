# frozen_string_literal: true

require 'spec_helper'

RSpec.describe V7CMS::StaticSite::Manifest do
  describe '.file_for' do
    it 'maps post and page paths to index files' do
      expect(described_class.file_for('/posts/hello')).to eq('posts/hello/index.html')
      expect(described_class.file_for('/pages/a/b')).to eq('pages/a/b/index.html')
    end

    it 'maps the home page to the root index file' do
      expect(described_class.file_for('/')).to eq('index.html')
    end

    it 'returns nil for paths this section does not build' do
      expect(described_class.file_for('/feed/other')).to be_nil
      expect(described_class.file_for('/about')).to be_nil
    end

    it 'returns nil for paths Apache would not serve from a built file' do
      %w[/posts/.. /posts/.htaccess /posts/a.b /posts/a/ /pages/a/ /pages/A /pages/a//b /pages/..].each do |path|
        expect(described_class.file_for(path)).to be_nil, "expected nil for #{path}"
      end
    end

    it 'returns nil for post paths with query or fragment characters' do
      expect(described_class.file_for('/posts/a?b')).to be_nil
      expect(described_class.file_for('/posts/a#b')).to be_nil
    end
  end

  it 'returns nil for post slugs the router would decode or split' do
    expect(described_class.file_for('/posts/%61')).to be_nil
    expect(described_class.file_for('/posts/a b')).to be_nil
    expect(described_class.file_for("/posts/a\tb")).to be_nil
    expect(described_class.file_for('/posts/a\\b')).to be_nil
  end

  describe '.paths' do
    it 'lists the home page, published posts, and published pages including layout pages' do
      V7CMS::Post.create!(title: 'Live', slug: 'live', content: 'x').publish!
      V7CMS::Post.create!(title: 'Draft', slug: 'draft', content: 'x')
      parent = V7CMS::Page.create!(title: 'Parent', slug: 'parent', content: 'x')
      parent.publish!
      V7CMS::Page.create!(title: 'Child', slug: 'child', content: 'x', parent: parent).publish!
      V7CMS::Page.create!(title: 'Blog', slug: 'blog', content: 'x', page_type: 'blog_list').publish!

      expect(described_class.paths).to contain_exactly('/', '/404.html', '/posts/live', '/pages/parent', '/pages/parent/child', '/pages/blog')
    end

    it 'lists the home page and the 404 page even when the site is empty' do
      expect(described_class.paths).to eq(%w[/ /404.html])
    end

    it 'leaves out an unpublished layout page' do
      V7CMS::Page.create!(title: 'Blog', slug: 'blog', content: 'x', page_type: 'blog_list')

      expect(described_class.paths).to eq(%w[/ /404.html])
    end

    it 'leaves out paths that cannot be built' do
      V7CMS::Post.create!(title: 'Dots', slug: 'a.b', content: 'x').publish!
      V7CMS::Post.create!(title: 'Fine', slug: 'fine', content: 'x').publish!

      expect(described_class.paths).to contain_exactly('/', '/404.html', '/posts/fine')
    end
  end

  describe 'the not-found page' do
    it 'maps /404.html to the root file 404.built' do
      expect(described_class.file_for('/404.html')).to eq('404.built')
    end

    it 'maps nothing else near it' do
      %w[/404 /404.html/ /404.htm /404.html.bak /x/404.html /pages/404.html /404.built].each do |path|
        expect(described_class.file_for(path)).to be_nil, "expected nil for #{path}"
      end
    end

    it 'lists it in paths, with or without the site URL' do
      expect(described_class.paths).to include('/404.html')
      V7CMS::Setting.instance.update!(site_url: 'https://example.com')
      expect(described_class.paths).to include('/404.html')
    end

    it 'is buildable while the site URL is blank' do
      expect(described_class.buildable?('/404.html')).to be(true)
    end

    it 'is owned at the top level' do
      expect(described_class::ROOT_FILES).to include('404.built')
      expect(described_class::OWNED_GLOBS).to include('404.built')
    end
  end

  describe 'feeds and sitemap' do
    it 'maps exactly the three paths to .built files' do
      expect(described_class.file_for('/feed/rss')).to eq('feed/rss.built')
      expect(described_class.file_for('/feed/atom')).to eq('feed/atom.built')
      expect(described_class.file_for('/sitemap.xml')).to eq('sitemap.built')
    end

    it 'maps nothing else near them' do
      %w[/feed /feed/ /feed/rss/ /feed/other /feed/rss/x /sitemap /sitemap.xml/ /feed/rss.xml /sitemap.xml.gz /feed/rss.built /sitemap.built].each do |path|
        expect(described_class.file_for(path)).to be_nil, "expected nil for #{path}"
      end
    end

    it 'lists them in paths only when the site URL is set' do
      expect(described_class.paths).to eq(%w[/ /404.html])

      V7CMS::Setting.instance.update!(site_url: 'https://example.com')
      expect(described_class.paths).to eq(%w[/ /404.html /feed/rss /feed/atom /sitemap.xml])

      V7CMS::Setting.instance.update!(site_url: '')
      expect(described_class.paths).to eq(%w[/ /404.html])
    end

    it 'owns exactly the feed files, the sitemap, the home page and the 404 page at the top level' do
      expect(described_class::ROOT_FILES).to eq(%w[index.html 404.built sitemap.built])
      expect(described_class::ROOT_FILES).to be_frozen
      expect(described_class::OWNED_GLOBS).to include('feed/rss.built', 'feed/atom.built', 'sitemap.built', 'index.html')
      expect(described_class::OWNED_GLOBS).not_to include(a_string_matching(%r{\Afeed/\*}))
    end
  end
end

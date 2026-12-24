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

    %w[café a[b]].each do |slug|
      it "builds the post with the slug #{slug} at its own directory, with its own content" do
        V7CMS::Post.create!(title: 'Other', slug: 'other', content: '<p>Other body</p>').publish!
        V7CMS::Post.create!(title: 'Mine', slug: slug, content: '<p>Mine body</p>').publish!
        FileUtils.rm_rf(File.join(root, 'posts'))

        result = described_class.build(["/posts/#{slug}"])
        get "/posts/#{ERB::Util.url_encode(slug)}"

        expect(result).to eq(built: ["/posts/#{slug}"], removed: [], failed: [])
        built = File.read(File.join(root, "posts/#{slug}/index.html"))
        expect(built).to include('Mine body')
        expect(built).not_to include('Other body')
        expect(last_response.body).to eq(built)
      end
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

    it 'reports a failure, not a removal, when the stale file cannot be deleted' do
      V7CMS::StaticSite::Writer.write('posts/gone/index.html', 'stale')
      target = File.join(File.expand_path(root), 'posts/gone/index.html')
      allow(File).to receive(:delete).and_call_original
      allow(File).to receive(:delete).with(target).and_raise(Errno::EACCES)

      result = described_class.build(['/posts/gone'])

      expect(result).to eq(built: [], removed: [], failed: ['/posts/gone'])
      expect(built?('posts/gone/index.html')).to be(true)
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

    it 'builds only the post with a plain slug when another slug would be percent-decoded' do
      V7CMS::Post.create!(title: 'A', slug: 'a', content: 'content of a').publish!
      V7CMS::Post.create!(title: 'Pct', slug: '%61', content: 'content of pct').publish!

      result = described_class.build_all

      expect(result[:built]).to contain_exactly('/', '/404.html', '/posts/a')
      expect(Dir.glob('posts/*/index.html', base: root)).to eq(['posts/a/index.html'])
      expect(File.read(File.join(root, 'posts/a/index.html'))).to include('content of a')
    end

    it 'ignores paths the manifest does not map' do
      expect(described_class.build(['/feed/other'])).to eq(built: [], removed: [], failed: [])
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

    describe 'with a blank Site URL' do
      let(:generated) { %w[feed/rss.built feed/atom.built sitemap.built] }
      let(:generated_paths) { %w[/feed/rss /feed/atom /sitemap.xml] }

      before do
        V7CMS::Setting.instance.update!(site_url: 'https://example.org')
        V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x').publish!
        described_class.build(generated_paths)
        V7CMS::Setting.first.update_column(:site_url, '')
        V7CMS::Setting.clear_cache!
      end

      it 'removes the feed and sitemap files and writes none, without rendering them' do
        expect(generated.all? { |relative| built?(relative) }).to be(true)
        expect(V7CMS::StaticSite::Renderer).not_to receive(:render)

        result = described_class.build(generated_paths)

        expect(result[:built]).to eq([])
        expect(result[:removed]).to match_array(generated_paths)
        expect(generated.none? { |relative| built?(relative) }).to be(true)
      end

      it 'leaves no feed or sitemap after a queued post change is flushed' do
        post = V7CMS::Post.find_by!(slug: 'hello')
        described_class.changed(post)
        described_class.flush

        expect(generated.none? { |relative| built?(relative) }).to be(true)
        expect(Dir.glob('**/*', base: root).select { |f| File.file?(File.join(root, f)) }
          .map { |f| File.read(File.join(root, f)) }.grep(/example\.org/)).to eq([])
      end

      it 'does not write them in a full build either' do
        described_class.build_all

        expect(generated.none? { |relative| built?(relative) }).to be(true)
      end
    end
  end

  describe '.build_all' do
    let(:renderer) { V7CMS::StaticSite::Renderer }
    let(:writer) { V7CMS::StaticSite::Writer }

    it 'renders the home page once when the first render creates the Setting and Theme rows' do
      expect(V7CMS::Setting.count).to eq(0)
      expect(V7CMS::Theme.count).to eq(0)
      expect(renderer).to receive(:render).with('/').once.and_call_original
      allow(renderer).to receive(:render).with(a_string_starting_with('/pages/')).and_call_original
      allow(renderer).to receive(:render).with('/404.html').and_call_original
      allow(renderer).to receive(:render).with(a_string_starting_with('/posts/')).and_call_original

      described_class.build_all
    end

    it 'does not leave the building flag set, so a later change still builds' do
      described_class.build_all
      described_class.build(['/'])
      expect(described_class).to receive(:run_build).and_call_original

      described_class.changed(V7CMS::Post.new(title: 'x', slug: 'x'))
    end

    # A file left over from before the build started.
    def write_stale(relative)
      writer.write(relative, 'stale')
    end

    it 'builds every manifest path and prunes files that belong to nothing' do
      V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x').publish!
      V7CMS::Page.create!(title: 'Live', slug: 'live', content: 'x').publish!
      write_stale('posts/old-slug/index.html')
      write_stale('pages/deleted/index.html')
      write_stale('pages/a/b/index.html')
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
      write_stale('pages/other/deep/index.html')

      described_class.build_all

      expect(built?("pages/#{child.full_slug_path}/index.html")).to be(true)
      expect(built?('pages/other/deep/index.html')).to be(false)
    end

    it 'keeps going and reports the file when a prune fails' do
      write_stale('posts/stale-a/index.html')
      write_stale('posts/stale-b/index.html')
      allow(writer).to receive(:delete).and_call_original
      allow(writer).to receive(:delete).with('posts/stale-a/index.html').and_raise(writer::UnsafePath, 'nope')

      result = nil
      expect { result = described_class.build_all }.not_to raise_error

      expect(built?('posts/stale-b/index.html')).to be(false)
      expect(built?('posts/stale-a/index.html')).to be(true)
      expect(result[:failed]).to include('posts/stale-a/index.html')
      expect(result[:removed]).to include('posts/stale-b/index.html')
    end

    it 'ignores a directory that has the name of an owned file' do
      %w[feed/rss feed/atom sitemap posts/odd/index.html].each do |relative|
        FileUtils.mkdir_p(File.join(root, relative))
      end

      result = nil
      expect { result = described_class.build_all }.not_to raise_error

      expect(result[:failed]).to eq([])
      expect(result[:removed]).to eq([])
      %w[feed/rss feed/atom sitemap posts/odd/index.html].each do |relative|
        expect(File.directory?(File.join(root, relative))).to be(true), "expected #{relative} to be left alone"
      end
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

    it 'keeps a stale file whose post is published while the build runs' do
      V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x').publish!
      late = V7CMS::Post.create!(title: 'Late', slug: 'late', content: 'late body')
      write_stale('posts/late/index.html')
      published = false
      allow(renderer).to receive(:render).and_wrap_original do |original, path|
        unless published
          published = true
          late.publish!
          described_class.build(['/posts/late'])
        end
        original.call(path)
      end

      described_class.build_all

      expect(File.read(File.join(root, 'posts/late/index.html'))).to include('late body')
    end

    it 'keeps a stale file that is rewritten while the build runs, even if no manifest lists it' do
      write_stale('posts/rewritten/index.html')
      V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x').publish!
      allow(renderer).to receive(:render).and_wrap_original do |original, path|
        writer.write('posts/rewritten/index.html', 'fresh')
        original.call(path)
      end

      result = described_class.build_all

      expect(File.read(File.join(root, 'posts/rewritten/index.html'))).to eq('fresh')
      expect(result[:removed]).not_to include('posts/rewritten/index.html')
    end

    it 'keeps a stale file rewritten with identical content and size during the build' do
      write_stale('posts/same/index.html')
      V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x').publish!
      allow(renderer).to receive(:render).and_wrap_original do |original, path|
        writer.write('posts/same/index.html', 'stale')
        original.call(path)
      end

      result = described_class.build_all

      expect(File.read(File.join(root, 'posts/same/index.html'))).to eq('stale')
      expect(result[:removed]).not_to include('posts/same/index.html')
    end

    it 'still prunes a stale file nothing touched during the build' do
      write_stale('posts/untouched/index.html')
      V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x').publish!

      result = described_class.build_all

      expect(built?('posts/untouched/index.html')).to be(false)
      expect(result[:removed]).to include('posts/untouched/index.html')
    end

    it 'prunes when the root path contains glob metacharacters' do
      original_root = described_class.root
      odd_root = File.join(original_root, 'odd[x]')
      FileUtils.mkdir_p(odd_root)
      described_class.root = odd_root
      write_stale('posts/stale/index.html')

      result = described_class.build_all

      expect(File.exist?(File.join(odd_root, 'posts/stale/index.html'))).to be(false)
      expect(result[:removed]).to include('posts/stale/index.html')
    ensure
      described_class.root = original_root
      FileUtils.rm_rf(odd_root) if odd_root
    end
  end

  describe 'build locking' do
    let(:renderer) { V7CMS::StaticSite::Renderer }
    let(:ok) { renderer::Result.new(200, 'page body', 'text/html') }
    let(:gone) { renderer::Result.new(404, '', 'text/html') }
    let(:lock_file) { File.join(root, '.static-build.lock') }

    # Makes the render of the given thread return a 200 only after the queue
    # is signalled; every other thread's render sees the page gone.
    def hold_render_of(holder, rendered, release)
      allow(renderer).to receive(:render) do
        next gone unless Thread.current == holder.call

        rendered << true
        release.pop
        ok
      end
    end

    # Runs a build whose render has returned a 200 and is held, then starts a
    # second build that sees the page gone. Returns whether the second build
    # was still waiting while the first was held.
    def run_interleaved_builds
      rendered = Queue.new
      release = Queue.new
      first = nil
      hold_render_of(-> { first }, rendered, release)
      first = Thread.new { described_class.build(['/posts/x']) }
      rendered.pop
      second_done = false
      second = Thread.new { described_class.build(['/posts/x']).tap { second_done = true } }
      second.join(0.5)
      held = !second_done
      release << true
      [first, second].each { |thread| raise 'build thread hung' unless thread.join(10) }
      held
    end

    it 'does not let a build write a response it rendered before another build removed the file' do
      second_was_held = run_interleaved_builds

      expect(second_was_held).to be(true)
      expect(built?('posts/x/index.html')).to be(false)
    end

    it 'lets a build start another build on the same thread without deadlocking' do
      allow(renderer).to receive(:render).with('/posts/outer').and_wrap_original do
        described_class.build(['/posts/inner'])
        ok
      end
      allow(renderer).to receive(:render).with('/posts/inner').and_return(ok)

      thread = Thread.new { described_class.build(['/posts/outer']) }

      expect(thread.join(5)).not_to be_nil
      expect(built?('posts/outer/index.html') && built?('posts/inner/index.html')).to be(true)
    end

    it 'releases the lock after each build so the next one can run' do
      allow(renderer).to receive(:render).and_return(ok)
      described_class.build(['/posts/a'])

      thread = Thread.new { described_class.build(['/posts/b']) }

      expect(thread.join(5)).not_to be_nil
    end

    it 'builds without the lock, and logs an error, when the lock file cannot be opened' do
      allow(File).to receive(:open).and_call_original
      allow(File).to receive(:open).with(lock_file, anything).and_raise(Errno::EACCES)
      allow(renderer).to receive(:render).and_return(ok)
      logger = instance_double(Logger)
      allow(described_class).to receive(:logger).and_return(logger)
      expect(logger).to receive(:error).with(a_string_matching(/lock/i))

      result = described_class.build(['/posts/x'])

      expect(result[:built]).to eq(['/posts/x'])
      expect(built?('posts/x/index.html')).to be(true)
    end

    it 'does not prune the lock file or count it in a full build result' do
      V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: 'x').publish!

      result = described_class.build_all

      expect(File.exist?(lock_file)).to be(true)
      expect(result[:removed]).to be_empty
      expect(result[:failed]).to be_empty
    end
  end
end

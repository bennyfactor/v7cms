# frozen_string_literal: true

require 'spec_helper'

RSpec.describe V7CMS::StaticSite::Renderer do
  it 'returns the same HTML a visitor gets for a published post' do
    post_record = V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: '<p>Body</p>')
    post_record.publish!

    result = described_class.render('/posts/hello')
    get '/posts/hello'

    expect(result).to be_ok
    expect(result.content_type).to include('text/html')
    expect(result.body).to eq(last_response.body)
  end

  it 'reports 404 for an unpublished post, even though an admin could preview it' do
    V7CMS::Post.create!(title: 'Draft', slug: 'draft', content: '<p>Body</p>')

    result = described_class.render('/posts/draft')

    expect(result.status).to eq(404)
    expect(result).not_to be_ok
  end

  it 'marks the request so the app can tell a build from a visit' do
    seen = nil
    allow(V7CMS::Application).to receive(:new!).and_wrap_original do |original, *args|
      app = original.call(*args)
      allow(app).to receive(:call).and_wrap_original do |call, env|
        seen = env['v7cms.static_build']
        call.call(env)
      end
      app
    end

    described_class.render('/posts/none')

    expect(seen).to be(true)
  end

  it 'renders anonymously: no session contents and no cookie reach the app' do
    seen = nil
    allow(V7CMS::Application).to receive(:new!).and_wrap_original do |original, *args|
      app = original.call(*args)
      allow(app).to receive(:call).and_wrap_original do |call, env|
        seen = env
        call.call(env)
      end
      app
    end

    described_class.render('/posts/none')

    expect(seen['rack.session']).to eq({})
    expect(seen).not_to have_key('HTTP_COOKIE')
  end

  describe 'path encoding' do
    # The first render creates the Setting and Theme rows, which reports a
    # change and starts a nested build that renders '/'. Create them first so
    # the only render is the one under test.
    before do
      V7CMS::Setting.instance
      V7CMS::Theme.instance
    end

    def path_info_seen_for(path)
      seen = nil
      allow(V7CMS::Application).to receive(:new!).and_wrap_original do |original, *args|
        app = original.call(*args)
        allow(app).to receive(:call).and_wrap_original do |call, env|
          seen = env['PATH_INFO']
          call.call(env)
        end
        app
      end
      described_class.render(path)
      seen
    end

    it 'leaves a multi-segment page path unchanged' do
      expect(path_info_seen_for('/pages/a/b')).to eq('/pages/a/b')
    end

    it 'percent-encodes each segment outside the unreserved set and keeps the separators' do
      expect(path_info_seen_for('/posts/café')).to eq('/posts/caf%C3%A9')
      expect(path_info_seen_for('/posts/a[b]')).to eq('/posts/a%5Bb%5D')
      expect(path_info_seen_for('/posts/a_b-c~d')).to eq('/posts/a_b-c~d')
    end
  end
end

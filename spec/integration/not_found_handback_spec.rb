# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe 'Handing an HTML 404 back to Apache', type: :request do
  let(:root) { Dir.mktmpdir('v7cms-handback') }
  let(:error_path) { File.join(root, 'error', '404.shtml') }
  let(:htaccess_path) { File.join(root, '.htaccess') }
  let(:handback) { '/__v7cms_not_found__' }
  let(:apache) { { 'SERVER_SOFTWARE' => 'Apache' } }

  before do
    allow(V7CMS).to receive(:project_root).and_return(root)
    FileUtils.mkdir_p(File.join(root, 'error'))
    File.write(error_path, '<!--#include virtual="/head.html" -->not here')
    HtaccessGenerator.generate
  end

  after { FileUtils.remove_entry(root) }

  def app
    CMS
  end

  def visit(path, env = apache, verb: :get)
    env 'rack.session', {}
    send(verb, path, {}, env)
    last_response
  end

  def expect_handed_back(response)
    expect(response.status).to eq(200)
    expect(response.headers['Location']).to eq(handback)
    expect(response.body).to eq('')
    expect(response.content_type).to include('text/html')
  end

  def expect_plain_not_found(response)
    expect(response.status).to eq(404)
    expect(response.headers['Location']).to be_nil
    expect(response.body).not_to be_empty
  end

  it 'has a .htaccess that names the site error page' do
    expect(File.read(htaccess_path)).to match(%r{^ErrorDocument 404 /error/404\.}) # sanity for the rest
  end

  describe 'when all five conditions hold' do
    it 'hands back an unknown URL' do
      expect_handed_back(visit('/no-such-thing'))
    end

    it 'hands back a POST to an unknown URL' do
      expect_handed_back(visit('/no-such-thing', verb: :post))
    end

    it 'hands back an unknown post' do
      expect_handed_back(visit('/posts/nope'))
    end

    it 'hands back an unknown page' do
      expect_handed_back(visit('/pages/nope'))
    end

    it 'hands back an unpublished post for a visitor' do
      V7CMS::Post.create!(title: 'Draft', slug: 'draft', content: '<p>x</p>')
      expect_handed_back(visit('/posts/draft'))
    end

    it 'hands back /404.html' do
      expect_handed_back(visit('/404.html'))
    end
  end

  describe 'with one condition switched off' do
    it 'leaves an API 404 alone' do
      admin = V7CMS::User.create!(email: 'a@example.com', name: 'A', provider: 'google_oauth2', uid: '1', admin: true)
      env 'rack.session', { user_id: admin.id }
      send(:get, '/api/nothing-here', {}, apache)
      response = last_response
      expect(response.status).to eq(404)
      expect(response.headers['Location']).to be_nil
      expect(JSON.parse(response.body)).to eq('error' => 'Not found')
    end

    it 'leaves JSON 404s from API routes alone' do
      %w[/api/posts/999999 /api/pages/999999 /api/menus/999999].each do |path|
        response = visit(path)
        expect(response.status).to be_in([401, 404]), path
        expect(response.headers['Location']).to be_nil, path
      end
    end

    it 'answers a static build as before' do
      expect_plain_not_found(visit('/no-such-thing', apache.merge('v7cms.static_build' => true)))
    end

    it 'answers as before without SERVER_SOFTWARE' do
      expect_plain_not_found(visit('/no-such-thing', {}))
    end

    it 'answers as before under puma' do
      expect_plain_not_found(visit('/no-such-thing', { 'SERVER_SOFTWARE' => 'puma 6.4.0' }))
    end

    it 'answers as before when there is no .htaccess' do
      File.delete(htaccess_path)
      expect_plain_not_found(visit('/no-such-thing'))
    end

    it 'answers as before when the site has no page of its own' do
      File.delete(error_path)
      HtaccessGenerator.generate
      expect(File.read(htaccess_path)).to include('ErrorDocument 404 /public/404.built')
      expect_plain_not_found(visit('/posts/nope'))
    end

    it 'answers as before when the .htaccess has no 404 line' do
      File.write(htaccess_path, "RewriteEngine On\n")
      expect_plain_not_found(visit('/no-such-thing'))
    end

    it 'never hands back the hand-back path itself' do
      expect_plain_not_found(visit(handback))
    end
  end

  it 'keeps a stored custom redirect ahead of the hand-back' do
    V7CMS::Redirect.create!(short_path: '/old-place', target_path: '/new-place')
    response = visit('/old-place')
    expect(response.status).to eq(301)
    expect(response.headers['Location']).to end_with('/new-place')
  end

  it 'notices a rewritten .htaccess' do
    expect_handed_back(visit('/no-such-thing'))

    File.write(htaccess_path, "ErrorDocument 404 /public/404.built\n")
    File.utime(Time.now + 60, Time.now + 60, htaccess_path)
    expect_plain_not_found(visit('/no-such-thing'))

    File.write(htaccess_path, "RewriteRule ^__v7cms_not_found__/?$ - [R=404,L]\nErrorDocument 404 /error/404.html\n")
    File.utime(Time.now + 120, Time.now + 120, htaccess_path)
    expect_handed_back(visit('/no-such-thing'))
  end

  it 'does not hand back when the .htaccess has the 404 error document but not the rewrite rule (before 0.4.8)' do
    stale = File.readlines(htaccess_path).grep_v(/__v7cms_not_found__/).join
    expect(stale).to include('ErrorDocument 404 /error/404.shtml')
    File.write(htaccess_path, stale)
    File.utime(Time.now + 60, Time.now + 60, htaccess_path)

    expect_plain_not_found(visit('/no-such-thing'))
    expect_plain_not_found(visit('/posts/nope'))
  end

  it 'does not hand back when only the rewrite rule is there' do
    File.write(htaccess_path, "RewriteRule ^__v7cms_not_found__/?$ - [R=404,L]\nErrorDocument 404 /public/404.built\n")
    File.utime(Time.now + 60, Time.now + 60, htaccess_path)
    expect_plain_not_found(visit('/no-such-thing'))
  end

  it 'reads the .htaccess once per modification time' do
    visit('/no-such-thing')
    expect(File).not_to receive(:readlines).with(htaccess_path)
    visit('/other-thing')
  end

  it 'does not change the built 404 page' do
    plain = visit('/no-such-thing', {}).body
    built = V7CMS::StaticSite::Renderer.render('/404.html')

    expect(built.status).to eq(200)
    expect(built.body).to eq(plain)
  end

  it 'never modifies the error file' do
    before = [File.read(error_path), File.mtime(error_path)]
    visit('/no-such-thing')
    visit('/posts/nope')
    expect([File.read(error_path), File.mtime(error_path)]).to eq(before)
  end
end

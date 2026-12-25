# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Pre-built 404 page', type: :request do
  let(:root) { V7CMS::StaticSite.root }
  let(:file) { File.join(root, '404.built') }

  def app
    CMS
  end

  def get_as_visitor(path)
    env 'rack.session', {}
    get path, {}, { 'HTTP_HOST' => 'elsewhere.test' }
    last_response
  end

  shared_examples 'a 404 page equal to the normal not-found page' do
    it 'answers /404.html with status 404 and the body of a normal 404' do
      normal = get_as_visitor('/no-such-page')
      expect(normal.status).to eq(404)

      response = get_as_visitor('/404.html')

      expect(response.status).to eq(404)
      expect(response.body).to eq(normal.body)
      expect(response.body).to include('Page Not Found')
      expect(response.content_type).to include('text/html')
    end

    it 'answers a static-build request with status 200 and the same body' do
      normal = get_as_visitor('/no-such-page')

      result = V7CMS::StaticSite::Renderer.render('/404.html')

      expect(result.status).to eq(200)
      expect(result.body).to eq(normal.body)
    end

    it 'builds a file equal to the normal 404 body' do
      V7CMS::StaticSite.build_all

      expect(File.read(file)).to eq(get_as_visitor('/no-such-page').body)
    end

    it 'has no canonical or share tags' do
      body = get_as_visitor('/404.html').body

      expect(body).not_to match(/rel="canonical"|og:url|og:title|twitter:/)
    end
  end

  context 'with the site URL set' do
    before { V7CMS::Setting.instance.update!(site_url: 'https://example.com') }

    it_behaves_like 'a 404 page equal to the normal not-found page'
  end

  context 'with the site URL blank' do
    it_behaves_like 'a 404 page equal to the normal not-found page'
  end

  it 'is rebuilt when a site setting changes' do
    V7CMS::StaticSite.build_all
    V7CMS::Setting.instance.update!(site_title: 'Renamed Site')

    expect(File.read(file)).to include('Renamed Site')
  end

  it 'is not rebuilt by a post change, since it shows no post data' do
    V7CMS::StaticSite.build_all
    before = File.stat(file).ino

    V7CMS::Post.create!(title: 'Story', slug: 'story', content: '<p>x</p>').publish!

    expect(File.stat(file).ino).to eq(before)
    expect(V7CMS::StaticSite::ChangeMap.paths_for(V7CMS::Post.find_by!(slug: 'story'))).not_to include('/404.html')
  end

  context 'when the site keeps its own public/404.html' do
    let(:own) { File.join(root, '404.html') }

    before do
      FileUtils.mkdir_p(root)
      File.write(own, 'the site own page')
    end

    it 'leaves it untouched by a build, and builds the page beside it' do
      V7CMS::StaticSite.build_all

      expect(File.read(own)).to eq('the site own page')
      expect(File.exist?(file)).to be(true)
    end

    it 'never prunes it' do
      V7CMS::StaticSite.build_all
      V7CMS::StaticSite.build_all

      expect(File.read(own)).to eq('the site own page')
    end
  end

  context 'when the builder root is the public folder the app serves static files from' do
    around do |example|
      previous = CMS.public_folder
      CMS.set :public_folder, root
      example.run
    ensure
      CMS.set :public_folder, previous
    end

    it 're-renders the page after a site title change, rather than copying the old file' do
      V7CMS::StaticSite.build_all
      expect(File.read(file)).not_to include('Second Title')

      V7CMS::Setting.instance.update!(site_title: 'Second Title')
      expect(File.read(file)).to include('Second Title')

      V7CMS::StaticSite.build_all
      expect(File.read(file)).to include('Second Title')
    end

    it 'builds the rendered page, not the site own public/404.html, which the static file handler would serve' do
      File.write(File.join(root, '404.html'), 'the site own page')

      V7CMS::StaticSite.build_all

      expect(File.read(file)).to eq(get_as_visitor('/no-such-page').body)
      expect(File.read(File.join(root, '404.html'))).to eq('the site own page')
    end
  end
end

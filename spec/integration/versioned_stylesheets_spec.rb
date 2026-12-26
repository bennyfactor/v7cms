# frozen_string_literal: true

require 'spec_helper'

# Apache caches CSS for 30 days, while built HTML is revalidated on every load,
# so the stylesheet URLs in a page must change when the CSS does.
RSpec.describe 'Versioned stylesheets', type: :request do
  def app
    CMS
  end

  def built(relative)
    File.read(File.join(V7CMS::StaticSite.root, relative))
  end

  def theme_href(html)
    html[%r{href="(/css/theme\.css\?v=[^"]+)"}, 1]
  end

  it 'versions output.css with the gem version in a rendered page' do
    get '/'

    expect(last_response.body).to include(%(href="/css/output.css?v=#{V7CMS::VERSION}"))
  end

  it 'versions theme.css in a rendered page' do
    get '/'

    expect(theme_href(last_response.body)).to start_with("/css/theme.css?v=#{V7CMS::VERSION}-")
  end

  it 'versions both stylesheets in a built page' do
    V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: '<p>Body</p>').publish!
    html = built('posts/hello/index.html')

    expect(html).to include(%(href="/css/output.css?v=#{V7CMS::VERSION}"))
    expect(theme_href(html)).to start_with("/css/theme.css?v=#{V7CMS::VERSION}-")
  end

  it 'changes the theme.css URL in built pages after a theme change' do
    V7CMS::Post.create!(title: 'Hello', slug: 'hello', content: '<p>Body</p>').publish!
    before = theme_href(built('posts/hello/index.html'))

    sleep 0.01
    V7CMS::Theme.instance.update!(header_style: 'prominent')

    expect(theme_href(built('posts/hello/index.html'))).not_to eq(before)
    expect(theme_href(built('index.html'))).to eq(theme_href(built('posts/hello/index.html')))
  end

  it 'leaves no unversioned gem CSS or JS reference in any gem view' do
    views = Dir.glob(File.expand_path('../../lib/v7cms/views/**/*.erb', __dir__))
    refs = views.flat_map { |f| File.read(f).scan(%r{(?:href|src)="(/(?:css|js)/[^"?]+\.(?:css|js))"}) }.flatten

    expect(refs).to eq([])
  end
end

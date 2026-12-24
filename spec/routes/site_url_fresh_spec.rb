require_relative '../spec_helper'

RSpec.describe 'Site URL read fresh', type: :request do
  before do
    Post.create!(title: 'First Post', slug: 'first-post', content: '<p>Body</p>').publish!
    Setting.instance.update!(site_url: 'https://old.example.com')
    Setting.instance # warm the per-process cache
  end

  # Changes the column without touching the cached instance or clearing the
  # cache, as another worker's save would.
  def change_site_url_behind_the_cache(value)
    Setting.where(id: Setting.instance.id).update_all(site_url: value)
  end

  it 'uses the new address in the canonical tag of the next request' do
    change_site_url_behind_the_cache('https://new.example.com')

    get '/posts/first-post'

    expect(last_response.body).to include('<link rel="canonical" href="https://new.example.com/posts/first-post">')
    expect(last_response.body).not_to include('old.example.com')
  end

  it 'uses the new address in the feeds' do
    change_site_url_behind_the_cache('https://new.example.com')

    get '/feed/rss'

    expect(last_response.body).to include('https://new.example.com/posts/first-post')
    expect(last_response.body).not_to include('old.example.com')
  end

  it 'uses the new address in the sitemap' do
    change_site_url_behind_the_cache('https://new.example.com')

    get '/sitemap.xml'

    expect(last_response.body).to include('<loc>https://new.example.com/posts/first-post</loc>')
    expect(last_response.body).not_to include('old.example.com')
  end

  it 'answers 404 for the sitemap and drops the canonical tag once the address is cleared elsewhere' do
    change_site_url_behind_the_cache('')

    get '/sitemap.xml'
    expect(last_response.status).to eq(404)

    get '/posts/first-post'
    expect(last_response.body).not_to include('rel="canonical"')
  end
end

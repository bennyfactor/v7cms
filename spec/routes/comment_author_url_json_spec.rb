require_relative '../spec_helper'

RSpec.describe 'Comment JSON with a stored author_url that fails validation' do
  let(:test_post) do
    post = Post.create!(title: 'Test Post', slug: 'test-post', content: 'Test content', status: 'ready')
    post.publish!
    post
  end
  let(:admin) { User.create!(email: 'admin@example.com', name: 'Admin', provider: 'google_oauth2', uid: '12345', admin: true) }
  let!(:bad) do
    Comment.create!(post: test_post, author_name: 'Bad', author_email: 'bad@example.com', content: 'x', approved: true).tap do |c|
      c.update_column(:author_url, 'javascript:alert(1)//http://x')
    end
  end
  let!(:good) do
    Comment.create!(post: test_post, author_name: 'Good', author_email: 'good@example.com', content: 'y', approved: true,
                    author_url: 'https://example.com/')
  end

  it 'omits the address from the public list and keeps a valid one' do
    get "/api/posts/#{test_post.id}/comments"

    urls = JSON.parse(last_response.body)['comments'].to_h { |c| [c['id'], c['author_url']] }
    expect(urls[bad.id]).to be_nil
    expect(urls[good.id]).to eq('https://example.com/')
  end

  it 'omits the address from the admin list' do
    env 'rack.session', { user_id: admin.id }

    get '/api/comments'

    env 'rack.session', { user_id: admin.id }

    get '/api/comments'

    urls = JSON.parse(last_response.body)['comments'].to_h { |c| [c['id'], c['author_url']] }
    expect(urls[bad.id]).to be_nil
    expect(urls[good.id]).to eq('https://example.com/')
  end
end

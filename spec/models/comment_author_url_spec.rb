require_relative '../spec_helper'

RSpec.describe Comment, '#author_url' do
  let(:post) do
    post = Post.create!(title: 'Test Post', slug: 'test-post', content: 'Test', status: 'ready')
    post.publish!
    post
  end

  def comment_with_url(url)
    Comment.new(post: post, author_name: 'John', author_email: 'john@example.com', content: 'Hi', author_url: url)
  end

  it 'accepts an http or https address' do
    expect(comment_with_url('https://example.com/a?b=c')).to be_valid
    expect(comment_with_url('http://example.com')).to be_valid
  end

  it 'accepts a blank address' do
    expect(comment_with_url('')).to be_valid
    expect(comment_with_url(nil)).to be_valid
  end

  it 'rejects a javascript address that merely contains an http address' do
    expect(comment_with_url('javascript:alert(1)//http://x')).not_to be_valid
  end

  it 'rejects an address that carries a quote and an attribute' do
    expect(comment_with_url('http://x" onclick="y')).not_to be_valid
  end

  it 'rejects trailing text after a valid address' do
    expect(comment_with_url("http://example.com\nfoo")).not_to be_valid
  end

  context 'with an address stored before the check was anchored' do
    let(:comment) do
      comment_with_url(nil).tap do |record|
        record.save!
        record.update_column(:author_url, 'javascript:alert(1)//http://x')
      end
    end

    it 'can still be moderated' do
      expect { comment.update!(approved: true) }.not_to raise_error
      expect { comment.update!(spam: true, approved: false) }.not_to raise_error
    end

    it 'cannot be changed to another bad address' do
      comment.author_url = 'javascript:alert(2)//http://y'

      expect(comment).not_to be_valid
    end
  end
end

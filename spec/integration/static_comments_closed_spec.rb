# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Comments on a built post when commenting is closed', type: :request do
  let(:env_keys) { %w[RECAPTCHA_SITE_KEY RECAPTCHA_PROJECT_ID RECAPTCHA_API_KEY] }

  around do |example|
    saved = env_keys.to_h { |k| [k, ENV.fetch(k, nil)] }
    env_keys.each { |k| ENV.delete(k) }
    example.run
  ensure
    saved.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
  end

  def built
    File.read(File.join(V7CMS::StaticSite.root, 'posts/hello/index.html'))
  end

  def built_file_exist?
    File.exist?(File.join(V7CMS::StaticSite.root, 'posts/hello/index.html'))
  end

  def publish_post(**attrs)
    V7CMS::Post.create!({ title: 'Hello', slug: 'hello', content: '<p>Body</p>' }.merge(attrs)).tap(&:publish!)
  end

  def add_comment(post_record, approved: true)
    post_record.comments.create!(author_name: 'Ann', author_email: 'ann@example.com', content: 'Nice', approved: approved)
  end

  shared_examples 'a closed post with an approved comment' do
    before do
      ENV['RECAPTCHA_SITE_KEY'] = 'abc'
      close_comments
    end

    it 'shows the heading, the closed notice, the list and the script' do
      expect(built).to include('Comments (<span id="comment-count">', 'id="comments-closed-message"',
                               'Comments are closed for this post.', 'id="comments-list"', '/js/comments.js')
    end

    it 'keeps the post id in the page' do
      expect(built).to include("POST_ID = #{post_record.id}")
    end

    it 'has no form' do
      expect(built).not_to include('id="comment-form"')
    end

    it 'loads no reCAPTCHA script' do
      expect(built).not_to include('google.com/recaptcha')
    end

    it 'does not print the site key' do
      expect(built).not_to include('abc')
    end
  end

  [['standard', ''], ['minimal', 'minimal']].each do |name, layout|
    context "with the #{name} post layout and comments closed on the post" do
      let!(:post_record) do
        V7CMS::Setting.instance.update!(layout_post: layout)
        publish_post.tap { |record| add_comment(record) }
      end

      def close_comments
        post_record.update!(comments_enabled: false)
      end

      it_behaves_like 'a closed post with an approved comment'
    end
  end

  context 'with commenting closed site-wide' do
    let(:post_record) { publish_post.tap { |record| add_comment(record) } }

    before { post_record }

    def close_comments
      V7CMS::Setting.instance.update!(allow_comments: false)
    end

    it_behaves_like 'a closed post with an approved comment'
  end

  it 'shows no comments block when comments are closed and the only comment is unapproved' do
    post_record = publish_post(comments_enabled: false)
    add_comment(post_record, approved: false)

    expect(built).not_to include('comments-list')
    expect(built).not_to include('/js/comments.js')
  end

  it 'shows no comments block when comments are closed and there are none' do
    publish_post(comments_enabled: false)

    expect(built).not_to include('comments-list')
    expect(built).not_to include('/js/comments.js')
  end

  it 'does not show a comment that is marked as spam on a closed post' do
    post_record = publish_post(comments_enabled: false)
    add_comment(post_record).update!(spam: true)

    expect(built).not_to include('comments-list')
  end

  describe 'rebuilding when approved comments change' do
    let!(:post_record) { publish_post(comments_enabled: false) }
    let!(:comment) { add_comment(post_record, approved: false) }

    def approve_and_check_block
      comment.update!(approved: true)
      expect(built).to include('comments-list')
    end

    it 'adds the block when the first comment is approved' do
      comment.update!(approved: true)

      expect(built).to include('id="comments-closed-message"')
    end

    it 'removes the block when the only approved comment is unapproved' do
      approve_and_check_block
      comment.update!(approved: false)

      expect(built).not_to include('comments-list')
    end

    it 'removes the block when the only approved comment is marked as spam' do
      approve_and_check_block
      comment.update!(spam: true, approved: false)

      expect(built).not_to include('comments-list')
    end

    it 'removes the block when the only approved comment is deleted' do
      approve_and_check_block
      comment.destroy

      expect(built).not_to include('comments-list')
    end

    it 'rebuilds the post at its current address when the post was renamed after the comment loaded it' do
      approve_and_check_block
      comment.post
      V7CMS::Post.find(post_record.id).update!(slug: 'renamed')

      comment.destroy

      renamed = File.read(File.join(V7CMS::StaticSite.root, 'posts/renamed/index.html'))
      expect(renamed).not_to include('comments-list')
    end

    it 'rebuilds only the comment\'s post' do
      allow(V7CMS::StaticSite).to receive(:build).and_call_original
      expect(V7CMS::StaticSite).to receive(:build).with(['/posts/hello']).and_call_original

      comment.update!(approved: true)
    end

    it 'still adds the block when a later save in a nested savepoint rolls back' do
      ActiveRecord::Base.transaction do
        comment.update!(approved: true)
        ActiveRecord::Base.transaction(requires_new: true) do
          comment.update!(content: 'Changed')
          raise ActiveRecord::Rollback
        end
      end

      expect(built).to include('comments-list')
    end

    it 'reports nothing for a later unrelated edit after a transaction rolled back entirely' do
      ActiveRecord::Base.transaction do
        comment.update!(approved: true)
        raise ActiveRecord::Rollback
      end
      # Same object, so any tracking state left on it by the rolled-back save is
      # still there; the reload only makes sure the edit below is content alone.
      comment.reload
      allow(V7CMS::StaticSite).to receive(:changed).and_call_original
      expect(V7CMS::StaticSite).not_to receive(:changed)

      comment.update!(content: 'Edited')
    end

    it 'does not rebuild for a new unapproved comment' do
      allow(V7CMS::StaticSite).to receive(:build).and_call_original
      expect(V7CMS::StaticSite).not_to receive(:build)

      add_comment(post_record, approved: false)
    end

    it 'does not rebuild when an unapproved comment is deleted' do
      allow(V7CMS::StaticSite).to receive(:build).and_call_original
      expect(V7CMS::StaticSite).not_to receive(:build)

      comment.destroy
    end

    it 'rebuilds for a comment created already approved' do
      allow(V7CMS::StaticSite).to receive(:build).and_call_original
      expect(V7CMS::StaticSite).to receive(:build).with(['/posts/hello']).and_call_original

      add_comment(post_record, approved: true)
    end
  end

  describe 'moving a comment to another post' do
    let!(:post_a) { publish_post(comments_enabled: false) }
    let!(:post_b) { publish_post(title: 'Other', slug: 'other', comments_enabled: false) }

    def built_other
      File.read(File.join(V7CMS::StaticSite.root, 'posts/other/index.html'))
    end

    it 'moves the comments block from the old post to the new one when the comment is listed' do
      comment = add_comment(post_a)
      expect(built).to include('comments-list')

      comment.update!(post: post_b)

      expect(built).not_to include('comments-list')
      expect(built_other).to include('comments-list')
    end

    it 'rebuilds neither post when the comment is not listed' do
      comment = add_comment(post_a, approved: false)
      allow(V7CMS::StaticSite).to receive(:build).and_call_original
      expect(V7CMS::StaticSite).not_to receive(:build)

      comment.update!(post: post_b)
    end

    it 'shows no block on either post when a comment is un-approved and then moved in one transaction' do
      comment = add_comment(post_a)
      ActiveRecord::Base.transaction do
        comment.update!(approved: false)
        comment.update!(post: post_b)
      end

      expect(built).not_to include('comments-list')
      expect(built_other).not_to include('comments-list')
    end

    it 'shows no block on either post when a comment is moved and then un-approved in one transaction' do
      comment = add_comment(post_a)
      ActiveRecord::Base.transaction do
        comment.update!(post: post_b)
        comment.update!(approved: false)
      end

      expect(built).not_to include('comments-list')
      expect(built_other).not_to include('comments-list')
    end

    it 'shows the block only on the new post when a comment is approved and then moved in one transaction' do
      comment = add_comment(post_a, approved: false)
      ActiveRecord::Base.transaction do
        comment.update!(approved: true)
        comment.update!(post: post_b)
      end

      expect(built).not_to include('comments-list')
      expect(built_other).to include('comments-list')
    end

    it 'leaves both pages alone when the move is rolled back' do
      comment = add_comment(post_a)
      ActiveRecord::Base.transaction do
        comment.update!(post: post_b)
        raise ActiveRecord::Rollback
      end

      expect(built).to include('comments-list')
      expect(built_other).not_to include('comments-list')
      expect(comment.reload.static_stale_post_ids).to eq([])
    end
  end

  describe 'approving through the admin route' do
    let(:user) { V7CMS::User.create!(email: 'test@example.com', name: 'Test', provider: 'google_oauth2', uid: '12345', admin: true) }
    let(:ajax) { { 'CONTENT_TYPE' => 'application/json', 'HTTP_X_REQUESTED_WITH' => 'XMLHttpRequest' } }
    let!(:post_record) { publish_post(comments_enabled: false) }
    let!(:comment) { add_comment(post_record, approved: false) }

    def app
      CMS
    end

    before { env 'rack.session', { user_id: user.id } }

    it 'adds the comments block to the built file, built once when the request ends' do
      allow(V7CMS::StaticSite).to receive(:build).and_call_original
      expect(V7CMS::StaticSite).to receive(:build).once.with(['/posts/hello']).and_call_original

      put "/api/comments/#{comment.id}/approve", '{}', ajax

      expect(last_response.status).to eq(200)
      expect(built).to include('id="comments-closed-message"', 'comments-list')
    end

    it 'still answers normally, and logs the failure, when the static build raises' do
      logger = instance_double(Logger, error: nil)
      allow(V7CMS::StaticSite).to receive(:logger).and_return(logger)
      allow(V7CMS::StaticSite::Renderer).to receive(:render).and_raise('renderer exploded')
      expect(logger).to receive(:error).with(a_string_including('Static build failed for /posts/hello'))

      put "/api/comments/#{comment.id}/approve", '{}', ajax

      expect(last_response.status).to eq(200)
      expect(comment.reload.approved).to be(true)
    end
  end

  it 'destroys a post that has approved comments without error and leaves no file' do
    post_record = publish_post
    add_comment(post_record)

    expect { post_record.destroy }.not_to raise_error
    expect(built_file_exist?).to be(false)
  end

  it 'queues one rebuild, not one per comment, when a post with comments is destroyed' do
    post_record = publish_post
    2.times { add_comment(post_record) }
    allow(V7CMS::StaticSite).to receive(:changed).and_call_original
    expect(V7CMS::StaticSite).to receive(:changed).once.with(post_record).and_call_original

    post_record.destroy
  end
end

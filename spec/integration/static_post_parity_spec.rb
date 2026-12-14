# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'Static post comments parity', type: :request do
  # Tripwire, not a behaviour test: there is no JavaScript runner in this repo,
  # so these only guard against the script drifting from the API's response shape.
  describe 'comments.js source' do
    let(:source) { File.read(File.expand_path('../../lib/v7cms/public/js/comments.js', __dir__)) }

    it 'reads the total from the pagination object the API returns' do
      expect(source).to include('pagination.total')
      expect(source).not_to include('data.total')
    end

    it 'does not ask the app whether comments are open before loading them' do
      expect(source).not_to include('fetch(`/api/posts/${postId}`)')
    end

    it 'handles a 403 from the comment POST as closed comments' do
      expect(source).to include('response.status === 403')
      expect(source).to include('Comments are closed for this post.')
    end
  end
end

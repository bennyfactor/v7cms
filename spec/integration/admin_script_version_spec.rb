# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'the admin page script tag' do # rubocop:disable RSpec/DescribeClass
  let(:html) { File.read(File.expand_path('../../lib/v7cms/public/admin/index.html', __dir__)) }

  # Apache caches .js for 30 days but revalidates HTML, so after an upgrade the
  # new admin page must ask for a script URL the old cache cannot answer.
  it 'asks for /js/admin.js with the gem version, so an upgrade is never run with the old script' do
    tag_version = html[%r{<script src="/js/admin\.js\?v=([^"]+)"></script>}, 1]

    expect(tag_version).to eq(V7CMS::VERSION), <<~MESSAGE
      lib/v7cms/public/admin/index.html loads /js/admin.js with ?v=#{tag_version.inspect}, but the gem version is #{V7CMS::VERSION}.
      Update the version in that script tag whenever you bump lib/v7cms/version.rb.
    MESSAGE
  end
end

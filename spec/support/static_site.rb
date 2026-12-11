# frozen_string_literal: true

require 'tmpdir'
require 'fileutils'

RSpec.configure do |config|
  config.around do |example|
    Dir.mktmpdir('v7cms_static_site') do |dir|
      previous = V7CMS::StaticSite.root
      V7CMS::StaticSite.root = dir
      begin
        example.run
      ensure
        Thread.current[:v7cms_static_site] = nil
        V7CMS::StaticSite.root = previous
      end
    end
  end
end

# frozen_string_literal: true

require 'logger'

module V7CMS
  # Builds the public site as files under public/ by rendering paths through
  # the application. See docs/ARCHITECTURE.md.
  module StaticSite
    class << self
      attr_writer :root, :logger

      def root
        @root ||= File.join(V7CMS.project_root, 'public')
      end

      def logger
        @logger ||= Logger.new($stdout)
      end
    end
  end
end

require_relative 'static_site/writer'
require_relative 'static_site/renderer'

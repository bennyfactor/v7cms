# frozen_string_literal: true

# Load all V7CMS services
require_relative 'services/feed_generator'
require_relative 'services/sitemap_generator'
require_relative 'services/gravatar_service'
require_relative 'services/htaccess_generator'
require_relative 'services/entry_script'
require_relative 'services/offline_switch'
require_relative 'services/image_variants'
require_relative 'services/request_log'
require_relative 'services/request_stats'
require_relative 'services/request_history'
require_relative 'services/static_site'
require_relative 'services/storage/base'
require_relative 'services/storage/local_adapter'
require_relative 'services/theme_generator'
require_relative 'services/form_renderer'
require_relative 'services/form_mailer'

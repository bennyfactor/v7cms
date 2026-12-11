# frozen_string_literal: true

# Load all V7CMS services
require_relative 'services/feed_generator'
require_relative 'services/gravatar_service'
require_relative 'services/htaccess_generator'
require_relative 'services/image_transformer'
require_relative 'services/static_html_helper'
require_relative 'services/static_site'
require_relative 'services/page_renderer'
require_relative 'services/post_renderer'
require_relative 'services/storage/base'
require_relative 'services/storage/local_adapter'
require_relative 'services/theme_generator'
require_relative 'services/form_renderer'
require_relative 'services/form_mailer'

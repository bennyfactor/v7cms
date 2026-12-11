# frozen_string_literal: true

module V7CMS
  module FormHelper
    extend self # rubocop:disable Style/ModuleFunction

    def find_form(slug)
      V7CMS::Form.published.includes(:form_fields).find_by(slug: slug)
    end

    def render_form(slug)
      form = find_form(slug)
      form ? V7CMS::FormRenderer.render(form) : ''
    end

    # Returns the content with each [form:slug] shortcode replaced by the
    # form's markup, and the Form records that were rendered (each once, in
    # order of first appearance). Shortcodes for missing or unpublished forms
    # become empty strings and are not reported.
    def expand_form_shortcodes(content)
      return [content, []] if content.nil?

      cache = {}
      html = content.gsub(/\[form:([a-z0-9-]+)\]/) do
        slug = ::Regexp.last_match(1)
        cache[slug] ||= render_with_record(slug)
        cache[slug].first
      end
      [html, cache.values.filter_map(&:last)]
    end

    def render_with_record(slug)
      form = find_form(slug)
      form ? [V7CMS::FormRenderer.render(form), form] : ['', nil]
    end

    def process_form_shortcodes(content)
      expand_form_shortcodes(content).first
    end
  end
end

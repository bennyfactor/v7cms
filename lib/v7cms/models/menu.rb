# frozen_string_literal: true

module V7CMS
  class Menu < ActiveRecord::Base
    has_many :menu_items, -> { order(:position) }, dependent: :destroy
    has_many :root_items, -> { where(parent_id: nil).order(:position) },
             class_name: 'V7CMS::MenuItem'

    LOCATIONS = %w[header footer sidebar].freeze

    validates :name, presence: true
    validates :slug, presence: true, uniqueness: true,
                     format: { with: /\A[a-z0-9_-]+\z/,
                               message: 'only allows lowercase letters, numbers, hyphens, and underscores' }
    validates :location, inclusion: { in: LOCATIONS }, allow_blank: true
    validate :unique_location

    before_validation :generate_slug, if: -> { slug.blank? && name.present? }
    before_validation :normalize_location

    include V7CMS::StaticSiteTracked

    def self.at_location(location)
      find_by(location: location)
    end

    def self.by_slug(slug)
      find_by(slug: slug)
    end

    def nested_items
      root_items.includes(children: :linkable, linkable: []).map(&:to_nested_hash)
    end

    private

    def normalize_location
      self.location = nil if location.blank?
    end

    def generate_slug
      self.slug = name.parameterize
    end

    def unique_location
      return if location.blank?

      existing = self.class.where(location: location)
      existing = existing.where.not(id: id) if persisted?
      errors.add(:location, 'is already assigned to another menu') if existing.exists?
    end
  end
end

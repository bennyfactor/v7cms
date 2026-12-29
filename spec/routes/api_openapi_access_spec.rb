# frozen_string_literal: true

require 'spec_helper'
require_relative '../../app/docs/api_docs'

# The OpenAPI document must say what the code does: every API route outside
# PUBLIC_API_ROUTES needs the admin session and can answer 401; the public
# routes need nothing.
RSpec.describe 'The OpenAPI document and the API login rule' do
  let(:document) { JSON.parse(ApiDocs.generate_spec.to_json) }

  def app_routes
    V7CMS::Application.routes.except('HEAD').flat_map do |verb, routes|
      routes.filter_map do |pattern, *|
        path = pattern.to_s
        "#{verb} #{path}" if path.start_with?('/api/')
      end
    end.uniq
  end

  # Every documented operation whose path is an app route under /api, as
  # [verb, document path, operation].
  def documented_api_operations
    document['paths'].flat_map do |path, operations|
      next [] unless path.start_with?('/api/')

      operations.map { |method, operation| [method.upcase, path, operation] }
    end
  end

  def route_path(doc_path)
    doc_path.gsub(/\{(\w+)\}/, ':\1')
  end

  def public?(verb, doc_path)
    V7CMS::Application.public_api_route?(verb, doc_path.gsub(/\{\w+\}/, '1'))
  end

  it 'describes the admin session as a security scheme' do
    scheme = document.dig('components', 'securitySchemes', 'adminSession')
    expect(scheme).to include('type' => 'apiKey', 'in' => 'cookie')
    expect(scheme['description']).to include('admin')
  end

  it 'documents a good share of the API (a sanity check on this spec)' do
    expect(documented_api_operations.length).to be > 25
  end

  it 'only documents operations on routes the app defines under /api' do
    undefined = documented_api_operations.map { |verb, path, _| "#{verb} #{route_path(path)}" } - app_routes
    expect(undefined).to be_empty, "Documented but not defined:\n  #{undefined.join("\n  ")}"
  end

  it 'gives every protected operation the admin session requirement and a 401 response' do
    offenders = documented_api_operations.filter_map do |verb, path, operation|
      next if public?(verb, path)

      problems = []
      problems << 'no security requirement' unless operation['security'] == [{ 'adminSession' => [] }]
      problems << 'no 401 response' unless operation.fetch('responses', {}).key?('401')
      "#{verb} #{path}: #{problems.join(', ')}" unless problems.empty?
    end
    expect(offenders).to be_empty, "Protected operations described wrongly:\n  #{offenders.join("\n  ")}"
  end

  it 'gives the public operations no security requirement and no 401 response' do
    public_operations = documented_api_operations.select { |verb, path, _| public?(verb, path) }
    expect(public_operations.map { |verb, path, _| "#{verb} #{path}" })
      .to contain_exactly('GET /api/auth/me', 'GET /api/auth/csrf', 'POST /api/auth/logout',
                          'GET /api/posts/{id}/comments', 'POST /api/posts/{id}/comments')
    public_operations.each do |verb, path, operation|
      expect(operation).not_to have_key('security'), "#{verb} #{path} declares a security requirement"
      expect(operation.fetch('responses', {})).not_to have_key('401'), "#{verb} #{path} lists a 401"
    end
  end

  it 'does not tie authentication to drafts only' do
    posts = document.dig('paths', '/api/posts', 'get')
    expect(posts['description']).to include('login')
    expect(posts['description']).not_to include('Authenticated users can include drafts')
  end
end

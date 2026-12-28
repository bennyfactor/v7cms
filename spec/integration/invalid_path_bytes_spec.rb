# frozen_string_literal: true

require 'spec_helper'
require 'rack/mock'

# Apache decodes percent-encoding before it hands the path to the app, so a
# request for /pages/%c0%af arrives with raw bytes that are not valid UTF-8.
# Such a path names nothing; looking it up used to raise and answer 500.
RSpec.describe 'A request path that is not valid UTF-8', type: :request do
  def call(path, method: 'GET', script_name: '')
    env = Rack::MockRequest.env_for('/', method: method)
    env['PATH_INFO'] = path.b
    env['SCRIPT_NAME'] = script_name
    status, headers, body = CMS.call(env)
    text = +''
    body.each { |part| text << part.to_s }
    body.close if body.respond_to?(:close)
    [status, headers, text]
  end

  invalid = {
    'a lone high byte in a page path' => "/pages/\xC0\xAF",
    'a lone high byte in a post path' => "/posts/\xFF",
    'a form path' => "/forms/\xFF",
    'a public API path' => "/api/posts/\xFF/comments",
    'a protected API path' => "/api/assets/\xFF",
    'an upload path' => "/upload/\xFF.jpg",
    'a vanity path' => "/\xC1\xA1bout",
    'a truncated multi-byte character' => "/pages/caf\xC3",
    'a Latin-1 byte' => "/posts/caf\xE9"
  }

  invalid.each do |name, path|
    it "answers 400 for #{name}" do
      status, headers, text = call(path)

      expect(status).to eq(400)
      expect(headers.transform_keys(&:downcase)['content-type']).to start_with('text/plain')
      expect(text).to eq("Bad Request\n")
    end

    # A server that does not decode the path (Puma) hands the app the encoded
    # form; the routes decode it themselves, so it must be refused as well.
    it "answers 400 for the percent-encoded form of #{name}" do
      encoded = path.b.gsub(/[\x80-\xFF]/n) { |byte| format('%%%02x', byte.ord) }

      expect(call(encoded).first).to eq(400)
    end
  end

  it 'answers 400 for every method' do
    %w[GET HEAD POST PUT DELETE].each do |method|
      expect(call("/pages/\xC0\xAF", method: method).first).to eq(400)
    end
  end

  it 'answers 400 under the FastCGI script name too' do
    expect(call("/pages/\xC0\xAF", script_name: '/index.fcgi').first).to eq(400)
  end

  it 'does not write the bytes back in the response' do
    _status, headers, text = call("/pages/\xC0\xAF<script>")

    expect(text).to eq("Bad Request\n")
    expect(headers.values.join).not_to include('<script>')
  end

  it 'leaves plain ASCII paths alone' do
    expect(call('/health').first).to eq(200)
    expect(call('/pages/nope-zz9').first).to eq(404)
  end

  # Valid UTF-8 delivered as raw bytes used to raise in the same lookups.
  {
    'a page path' => "/pages/caf\xC3\xA9",
    'a post path' => "/posts/caf\xC3\xA9",
    'a vanity path' => "/caf\xC3\xA9",
    'a form path' => "/forms/caf\xC3\xA9",
    'a public API path' => "/api/posts/caf\xC3\xA9/comments",
    'an upload path' => "/upload/caf\xC3\xA9.jpg"
  }.each do |name, path|
    it "answers 404, not an error, for valid UTF-8 bytes in #{name}" do
      expect(call(path).first).to eq(404)
    end

    it "answers 404 for the percent-encoded form of #{name}" do
      encoded = path.b.gsub(/[\x80-\xFF]/n) { |byte| format('%%%02X', byte.ord) }

      expect(call(encoded).first).to eq(404)
    end
  end

  it 'keeps the per-request rebuild bookkeeping balanced for a rejected request' do
    expect(V7CMS::StaticSite).to receive(:begin_request).once.and_call_original
    expect(V7CMS::StaticSite).to receive(:end_request).once.and_call_original

    call("/pages/\xC0\xAF")
  end
end

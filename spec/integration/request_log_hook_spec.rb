# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

# The hook must record the status the visitor (or Apache) finally gets, on every
# way a request can end.
RSpec.describe 'Request log hook', type: :request do
  let(:root) { Dir.mktmpdir('v7cms-request-log-hook') }
  let(:log_file) { File.join(root, 'log', "requests-#{Time.now.strftime('%Y-%m-%d')}.log") }
  let(:apache) { { 'SERVER_SOFTWARE' => 'Apache' } }

  around do |example|
    saved = ENV.fetch('V7CMS_REQUEST_LOG', nil)
    ENV['V7CMS_REQUEST_LOG'] = '1'
    V7CMS::RequestLog.reset!
    example.run
  ensure
    saved.nil? ? ENV.delete('V7CMS_REQUEST_LOG') : ENV['V7CMS_REQUEST_LOG'] = saved
    V7CMS::RequestLog.reset!
    FileUtils.rm_rf(root)
  end

  before { allow(V7CMS).to receive(:project_root).and_return(root) }

  def app
    CMS
  end

  def entries
    return [] unless File.exist?(log_file)

    File.readlines(log_file, chomp: true).map { |line| line.split("\t") }
  end

  it 'logs a 200' do
    get '/health'

    expect(last_response.status).to eq(200)
    expect(entries.map { |e| e[1..] }).to eq([%w[GET /health 200]])
  end

  it 'logs a plain 404 with its status and no marker' do
    get '/posts/nope'

    expect(last_response.status).to eq(404)
    expect(entries.map { |e| e[1..] }).to eq([%w[GET /posts/nope 404]])
  end

  it 'logs a 404 handed back to Apache as a 404 with the marker' do
    FileUtils.mkdir_p(File.join(root, 'error'))
    File.write(File.join(root, 'error', '404.shtml'), 'x')
    HtaccessGenerator.generate
    env 'rack.session', {}
    get '/posts/nope', {}, apache

    expect(last_response.status).to eq(200)
    expect(last_response.headers['Location']).to eq('/__v7cms_not_found__')
    expect(entries.map { |e| e[1..] }).to eq([%w[GET /posts/nope 404 handed-back]])
  end

  it 'logs a request that ends in halt' do
    get '/api/posts/999999/comments/1', { secret: 'x' }
    status = last_response.status

    expect(status).to be >= 400
    expect(entries.map { |e| e[1..] }).to eq([['GET', '/api/posts/999999/comments/1', status.to_s]])
  end

  it 'logs a redirect' do
    get '/admin'

    expect(last_response.status).to be_between(300, 399)
    expect(entries.map { |e| e[1..] }).to eq([['GET', '/admin', last_response.status.to_s]])
  end

  it 'logs a raised error as 500 when the app turns it into a 500 response' do
    allow(V7CMS::Post).to receive(:published).and_raise(RuntimeError, 'boom')
    previous = [CMS.raise_errors, CMS.show_exceptions]
    CMS.set :raise_errors, false
    CMS.set :show_exceptions, false
    get '/'

    expect(last_response.status).to eq(500)
    expect(entries.map { |e| e[1..] }).to eq([%w[GET / 500]])
  ensure
    CMS.set :raise_errors, previous[0]
    CMS.set :show_exceptions, previous[1]
  end

  it 'logs a 500 and re-raises when an exception escapes the app (middleware on its own)' do
    stack = V7CMS::RequestLog::Middleware.new(->(_env) { raise 'boom' })

    expect { stack.call(Rack::MockRequest.env_for('/crash?x=1')) }.to raise_error(RuntimeError, 'boom')
    expect(entries.map { |e| e[1..] }).to eq([%w[GET /crash 500]])
  end

  it 'logs POSTs too, without the body' do
    post '/api/auth/logout', { password: 'hunter2' }

    expect(entries.length).to eq(1)
    expect(entries.first[1]).to eq('POST')
    expect(File.read(log_file)).not_to include('hunter2')
  end

  it 'does not log requests the static builder makes' do
    get '/', {}, { 'v7cms.static_build' => true }

    expect(File).not_to exist(log_file)
  end

  it 'does not log when switched off' do
    ENV['V7CMS_REQUEST_LOG'] = 'off'
    get '/health'

    expect(File).not_to exist(log_file)
  end

  it 'does not fail the request when the log cannot be written' do
    allow(File).to receive(:open).and_call_original
    allow(File).to receive(:open).with(log_file, 'a').and_raise(Errno::EACCES)

    expect { get '/health' }.to output(/request log/i).to_stderr
    expect(last_response.status).to eq(200)
  end
end

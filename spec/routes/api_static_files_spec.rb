# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'fileutils'

RSpec.describe 'Static files and the API', type: :request do
  let(:public_dir) { Dir.mktmpdir('v7cms-api-static') }
  let(:admin_user) { V7CMS::User.create!(email: 'admin@example.com', name: 'Admin', provider: 'google_oauth2', uid: '123', admin: true) }

  def app
    CMS
  end

  around do |example|
    original = CMS.public_folder
    FileUtils.mkdir_p(File.join(public_dir, 'api'))
    File.write(File.join(public_dir, 'api', 'posts'), 'FILE-POSTS-SECRET')
    File.write(File.join(public_dir, 'api', 'settings.json'), 'FILE-SETTINGS-SECRET')
    File.write(File.join(public_dir, 'plain.txt'), 'plain file')
    CMS.set :public_folder, public_dir
    example.run
  ensure
    CMS.set :public_folder, original
    FileUtils.remove_entry(public_dir)
  end

  context 'without a login' do
    before { env 'rack.session', {} }

    ['/api/posts', '/%61pi/posts', '/api/settings.json', '/%61pi/settings.json'].each do |path|
      it "answers 401 for #{path} and never returns the file" do
        get path

        expect(last_response.status).to eq(401)
        expect(last_response.body).not_to include('SECRET')
      end
    end
  end

  context 'with an admin login' do
    before { env 'rack.session', { user_id: admin_user.id } }

    it 'returns the API JSON for /api/posts, not the file' do
      get '/api/posts'

      expect(last_response.status).to eq(200)
      expect(last_response.body).not_to include('FILE-POSTS-SECRET')
      expect(JSON.parse(last_response.body)).to be_a(Hash).or be_a(Array)
    end
  end

  it 'still serves a static file that is not under /api' do
    get '/plain.txt'

    expect(last_response.status).to eq(200)
    expect(last_response.body).to eq('plain file')
  end
end

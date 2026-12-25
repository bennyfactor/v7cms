require 'spec_helper'

RSpec.describe Redirect, type: :model do
  describe 'validations' do
    it 'requires short_path' do
      redirect = Redirect.new(target_path: '/posts/test')
      expect(redirect).not_to be_valid
      expect(redirect.errors[:short_path]).to include("can't be blank")
    end

    it 'requires target_path' do
      redirect = Redirect.new(short_path: '/test')
      expect(redirect).not_to be_valid
      expect(redirect.errors[:target_path]).to include("can't be blank")
    end

    it 'requires unique short_path' do
      Redirect.create!(short_path: '/test', target_path: '/posts/test')
      redirect = Redirect.new(short_path: '/test', target_path: '/posts/other')
      expect(redirect).not_to be_valid
      expect(redirect.errors[:short_path]).to include('has already been taken')
    end
  end

  describe '#normalize_paths' do
    it 'adds leading slash to short_path if missing' do
      redirect = Redirect.create!(short_path: 'test', target_path: '/posts/test')
      expect(redirect.short_path).to eq('/test')
    end

    it 'adds leading slash to target_path if missing' do
      redirect = Redirect.create!(short_path: '/test', target_path: 'posts/test')
      expect(redirect.target_path).to eq('/posts/test')
    end

    it 'removes multiple leading slashes from short_path' do
      redirect = Redirect.create!(short_path: '///test', target_path: '/posts/test')
      expect(redirect.short_path).to eq('/test')
    end

    it 'strips a trailing slash from short_path so /foo and /foo/ are one redirect' do
      redirect = Redirect.new(short_path: '/foo/', target_path: '/posts/foo')
      redirect.valid?
      expect(redirect.short_path).to eq('/foo')
    end

    it 'strips a run of trailing slashes' do
      redirect = Redirect.new(short_path: '/foo//', target_path: '/posts/foo')
      redirect.valid?
      expect(redirect.short_path).to eq('/foo')
    end

    it 'treats /foo as a duplicate of a legacy row stored as /foo/' do
      legacy = Redirect.create!(short_path: '/foo-tmp', target_path: '/posts/foo')
      legacy.update_column(:short_path, '/foo/')
      redirect = Redirect.new(short_path: '/foo', target_path: '/posts/other')
      expect(redirect).not_to be_valid
      expect(redirect.errors[:short_path]).to include('has already been taken')
    end

    it 'treats /foo/ as a duplicate of an existing /foo' do
      Redirect.create!(short_path: '/foo', target_path: '/posts/foo')
      redirect = Redirect.new(short_path: '/foo/', target_path: '/posts/other')
      expect(redirect).not_to be_valid
      expect(redirect.errors[:short_path]).to include('has already been taken')
    end

    it 'does not modify paths that already start with /' do
      redirect = Redirect.create!(short_path: '/test', target_path: '/posts/test')
      expect(redirect.short_path).to eq('/test')
      expect(redirect.target_path).to eq('/posts/test')
    end
  end

  describe '#short_path_not_reserved' do
    it 'rejects root path' do
      redirect = Redirect.new(short_path: '/', target_path: '/posts/test')
      expect(redirect).not_to be_valid
      expect(redirect.errors[:short_path]).to include('conflicts with reserved path')
    end

    it 'rejects /admin path' do
      redirect = Redirect.new(short_path: '/admin', target_path: '/posts/test')
      expect(redirect).not_to be_valid
      expect(redirect.errors[:short_path]).to include('conflicts with reserved path')
    end

    it 'rejects /api path' do
      redirect = Redirect.new(short_path: '/api', target_path: '/posts/test')
      expect(redirect).not_to be_valid
      expect(redirect.errors[:short_path]).to include('conflicts with reserved path')
    end

    it 'rejects /auth path' do
      redirect = Redirect.new(short_path: '/auth', target_path: '/posts/test')
      expect(redirect).not_to be_valid
      expect(redirect.errors[:short_path]).to include('conflicts with reserved path')
    end

    it 'rejects /feed path' do
      redirect = Redirect.new(short_path: '/feed', target_path: '/posts/test')
      expect(redirect).not_to be_valid
      expect(redirect.errors[:short_path]).to include('conflicts with reserved path')
    end

    it 'rejects /posts path' do
      redirect = Redirect.new(short_path: '/posts', target_path: '/pages/test')
      expect(redirect).not_to be_valid
      expect(redirect.errors[:short_path]).to include('conflicts with reserved path')
    end

    it 'rejects /pages path' do
      redirect = Redirect.new(short_path: '/pages', target_path: '/posts/test')
      expect(redirect).not_to be_valid
      expect(redirect.errors[:short_path]).to include('conflicts with reserved path')
    end

    it 'rejects paths starting with reserved paths' do
      redirect = Redirect.new(short_path: '/admin/test', target_path: '/posts/test')
      expect(redirect).not_to be_valid
      expect(redirect.errors[:short_path]).to include('conflicts with reserved path')
    end

    it 'allows non-reserved paths' do
      redirect = Redirect.new(short_path: '/pricing', target_path: '/posts/pricing-page')
      expect(redirect).to be_valid
    end

    it 'rejects /public and everything under it, whatever the reserved list says' do
      allow(HtaccessGenerator).to receive(:generate).and_return(true)
      Setting.instance.update!(reserved_redirect_paths: '/admin,/api')

      %w[/public /public/404.built /public/pages/x/index.html].each do |path|
        redirect = Redirect.new(short_path: path, target_path: '/posts/test')
        expect(redirect).not_to be_valid, "expected #{path} rejected"
        expect(redirect.errors[:short_path]).to include('conflicts with reserved path')
      end
    end

    it 'allows a path that only starts with the letters of public' do
      expect(Redirect.new(short_path: '/publications', target_path: '/posts/test')).to be_valid
    end

    context 'with custom reserved paths from settings' do
      before do
        # Mock HtaccessGenerator to avoid file operations
        allow(HtaccessGenerator).to receive(:generate).and_return(true)
        # Update settings with custom reserved paths
        Setting.instance.update!(reserved_redirect_paths: '/admin,/api,/custom,/imgs')
      end

      it 'rejects custom reserved path /custom' do
        redirect = Redirect.new(short_path: '/custom', target_path: '/posts/test')
        expect(redirect).not_to be_valid
        expect(redirect.errors[:short_path]).to include('conflicts with reserved path')
      end

      it 'rejects custom reserved path /imgs' do
        redirect = Redirect.new(short_path: '/imgs', target_path: '/posts/test')
        expect(redirect).not_to be_valid
        expect(redirect.errors[:short_path]).to include('conflicts with reserved path')
      end

      it 'still rejects default reserved paths' do
        redirect = Redirect.new(short_path: '/admin', target_path: '/posts/test')
        expect(redirect).not_to be_valid
        expect(redirect.errors[:short_path]).to include('conflicts with reserved path')
      end

      it 'allows paths that were previously reserved but removed from settings' do
        redirect = Redirect.new(short_path: '/feed', target_path: '/posts/test')
        expect(redirect).to be_valid
      end
    end

    context 'when settings table does not exist' do
      before do
        # Mock Setting.instance to raise an error (simulating missing table)
        allow(Setting).to receive(:instance).and_raise(StandardError)
      end

      it 'falls back to hardcoded defaults' do
        redirect = Redirect.new(short_path: '/admin', target_path: '/posts/test')
        expect(redirect).not_to be_valid
        expect(redirect.errors[:short_path]).to include('conflicts with reserved path')
      end
    end
  end

  describe '#regenerate_htaccess callback' do
    before do
      # Allow HtaccessGenerator.generate to be called without errors
      allow(HtaccessGenerator).to receive(:generate).and_return(true)
    end

    it 'calls HtaccessGenerator.generate after save' do
      expect(HtaccessGenerator).to receive(:generate)
      Redirect.create!(short_path: '/test', target_path: '/posts/test')
    end

    it 'calls HtaccessGenerator.generate after destroy' do
      redirect = Redirect.create!(short_path: '/test', target_path: '/posts/test')
      expect(HtaccessGenerator).to receive(:generate)
      redirect.destroy
    end
  end
end

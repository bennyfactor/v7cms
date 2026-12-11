# frozen_string_literal: true

require 'spec_helper'

RSpec.describe V7CMS::StaticSite do
  let(:post_record) { V7CMS::Post.new(slug: 'hello') }
  let(:result) { { built: [], removed: [], failed: [] } }
  let(:builds) { [] }
  let(:full_builds) { [] }

  before do
    allow(described_class).to receive(:build) do |paths|
      builds << paths
      result
    end
    allow(described_class).to receive(:build_all) do
      full_builds << :all
      result
    end
    allow(V7CMS::StaticSite::ChangeMap).to receive(:paths_for).and_call_original
  end

  it 'builds immediately outside a deferring block' do
    allow(V7CMS::StaticSite::ChangeMap).to receive(:paths_for).with(post_record).and_return(['/posts/hello'])

    described_class.changed(post_record)

    expect(builds).to eq([['/posts/hello']])
  end

  it 'builds once at the end of a deferring block' do
    allow(V7CMS::StaticSite::ChangeMap).to receive(:paths_for).and_return(['/posts/a'], ['/posts/b'], ['/posts/a'])

    described_class.deferring do
      3.times { described_class.changed(post_record) }
      expect(builds).to be_empty
    end

    expect(builds).to contain_exactly(contain_exactly('/posts/a', '/posts/b'))
  end

  it 'does a single full build when any change is site-wide' do
    allow(V7CMS::StaticSite::ChangeMap).to receive(:paths_for).and_return(['/posts/a'], :all)

    described_class.deferring { 2.times { described_class.changed(post_record) } }

    expect([full_builds.size, builds]).to eq([1, []])
  end

  it 'flushes only at the outermost deferring block' do
    allow(V7CMS::StaticSite::ChangeMap).to receive(:paths_for).and_return(['/posts/a'])

    described_class.deferring do
      described_class.deferring { described_class.changed(post_record) }
      expect(builds).to be_empty
    end

    expect(builds.size).to eq(1)
  end

  it 'still flushes when the block raises' do
    allow(V7CMS::StaticSite::ChangeMap).to receive(:paths_for).and_return(['/posts/a'])

    expect do
      described_class.deferring do
        described_class.changed(post_record)
        raise 'boom'
      end
    end.to raise_error('boom')

    expect(builds.size).to eq(1)
  end

  it 'ignores changes reported while a build is running' do
    allow(V7CMS::StaticSite::ChangeMap).to receive(:paths_for).and_return(['/posts/a'])
    allow(described_class).to receive(:build) do |paths|
      builds << paths
      described_class.changed(post_record)
      result
    end

    described_class.changed(post_record)

    expect(builds.size).to eq(1)
  end

  it 'never raises out of changed' do
    allow(V7CMS::StaticSite::ChangeMap).to receive(:paths_for).and_raise('boom')

    expect { described_class.changed(post_record) }.not_to raise_error
  end

  it 'recovers when a previous request never ended' do
    described_class.begin_request # leaked: no matching end_request
    allow(V7CMS::StaticSite::ChangeMap).to receive(:paths_for).and_return(['/posts/a'])

    described_class.begin_request(fresh: true)
    described_class.changed(post_record)
    described_class.end_request

    expect(builds.size).to eq(1)
  end

  it 'does not let a stray end_request push the depth below zero' do
    allow(V7CMS::StaticSite::ChangeMap).to receive(:paths_for).and_return(['/posts/a'])

    described_class.end_request
    described_class.changed(post_record)

    expect(builds.size).to eq(1)
  end
end

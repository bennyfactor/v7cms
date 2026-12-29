# frozen_string_literal: true

require 'spec_helper'
require 'rake'
require 'tmpdir'
require 'open3'
require 'rbconfig'

RSpec.describe 'v7cms:offline and v7cms:online' do # rubocop:disable RSpec/DescribeClass
  let(:root) { Dir.mktmpdir('v7cms-offline-task') }
  let(:flag) { File.join(root, 'offline.flag') }

  before do
    Rake.application = Rake::Application.new
    load File.join(V7CMS.gem_root, 'lib/v7cms/tasks/v7cms.rake')
    allow(V7CMS).to receive(:project_root).and_return(root)
  end

  around do |example|
    original = Rake.application
    example.run
  ensure
    Rake.application = original
    FileUtils.rm_rf(root)
  end

  def run(task)
    Rake::Task[task].invoke
  end

  it 'takes the site offline and says the .htaccess needs regenerating when it has no rule' do
    expect { run('v7cms:offline') }.to output(/offline.*\n.*v7cms:htaccess/m).to_stdout
    expect(File.file?(flag)).to be(true)
  end

  it 'says nothing about the .htaccess when it has the rule' do
    HtaccessGenerator.generate
    expect { run('v7cms:offline') }.not_to output(/v7cms:htaccess/).to_stdout
    expect(File.file?(flag)).to be(true)
  end

  it 'brings the site back' do
    V7CMS::OfflineSwitch.new(project_root: root).offline!
    expect { run('v7cms:online') }.to output(/online/).to_stdout
    expect(File.exist?(flag)).to be(false)
  end

  # A site whose app no longer starts must still be switchable.
  it 'runs without loading the gem or the app' do
    script = <<~RUBY
      require 'rake'
      load #{File.join(V7CMS.gem_root, 'lib/v7cms/tasks/v7cms.rake').inspect}
      Rake::Task['v7cms:offline'].invoke
      Rake::Task['v7cms:online'].invoke
      abort 'the app was loaded' if defined?(V7CMS::Application) || defined?(Sinatra)
      print File.exist?('offline.flag') ? 'still offline' : 'back online'
    RUBY
    output, status = Open3.capture2e(RbConfig.ruby, '-e', script, chdir: root)

    expect(status).to be_success, output
    expect(output).to include('The site is offline', 'back online')
  end
end

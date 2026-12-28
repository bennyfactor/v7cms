# frozen_string_literal: true

require 'spec_helper'
require 'tempfile'

RSpec.describe 'Assets API', type: :request do
  let(:admin_user) { V7CMS::User.create!(email: 'admin@example.com', name: 'Admin', provider: 'google_oauth2', uid: '123', admin: true) }
  let(:asset_attributes) do
    {
      filename: 'photo.jpg',
      original_filename: 'My Photo.jpg',
      content_type: 'image/jpeg',
      file_size: 1024,
      storage_key: '2025/12/photo.jpg',
      width: 800,
      height: 600
    }
  end

  def login_as(user)
    env 'rack.session', { user_id: user.id }
  end

  describe 'GET /api/assets' do
    before { login_as(admin_user) }

    it 'returns empty array when no assets' do
      get '/api/assets'
      expect(last_response).to be_ok
      expect(JSON.parse(last_response.body)['assets']).to eq([])
    end

    it 'returns paginated assets' do
      3.times do |i|
        V7CMS::Asset.create!(asset_attributes.merge(storage_key: "2025/12/photo-#{i}.jpg", filename: "photo-#{i}.jpg"))
      end

      get '/api/assets', per_page: 2
      body = JSON.parse(last_response.body)

      expect(body['assets'].length).to eq(2)
      expect(body['pagination']['total']).to eq(3)
      expect(body['pagination']['pages']).to eq(2)
    end

    it 'filters by type' do
      V7CMS::Asset.create!(asset_attributes.merge(storage_key: '2025/12/a.jpg'))
      V7CMS::Asset.create!(asset_attributes.merge(storage_key: '2025/12/b.pdf', content_type: 'application/pdf'))

      get '/api/assets', type: 'image'
      body = JSON.parse(last_response.body)

      expect(body['assets'].length).to eq(1)
      expect(body['assets'][0]['content_type']).to eq('image/jpeg')
    end

    it 'searches by filename' do
      V7CMS::Asset.create!(asset_attributes.merge(storage_key: '2025/12/cat.jpg', filename: 'cat.jpg', original_filename: 'cat.jpg'))
      V7CMS::Asset.create!(asset_attributes.merge(storage_key: '2025/12/dog.jpg', filename: 'dog.jpg', original_filename: 'dog.jpg'))

      get '/api/assets', search: 'cat'
      body = JSON.parse(last_response.body)

      expect(body['assets'].length).to eq(1)
      expect(body['assets'][0]['filename']).to eq('cat.jpg')
    end
  end

  describe 'GET /api/assets/:id' do
    before { login_as(admin_user) }

    it 'returns asset details' do
      asset = V7CMS::Asset.create!(asset_attributes)

      get "/api/assets/#{asset.id}"
      expect(last_response).to be_ok

      body = JSON.parse(last_response.body)
      expect(body['id']).to eq(asset.id)
      expect(body['url']).to eq('/upload/2025/12/photo.jpg')
    end

    it 'returns 404 for non-existent asset' do
      get '/api/assets/99999'
      expect(last_response.status).to eq(404)
    end
  end

  describe 'PUT /api/assets/:id' do
    it 'requires authentication' do
      asset = V7CMS::Asset.create!(asset_attributes)

      put "/api/assets/#{asset.id}", { alt_text: 'Updated' }.to_json, 'CONTENT_TYPE' => 'application/json'
      expect(last_response.status).to eq(401)
    end

    it 'updates alt_text when authenticated' do
      login_as(admin_user)
      asset = V7CMS::Asset.create!(asset_attributes)

      put "/api/assets/#{asset.id}", { alt_text: 'A beautiful photo' }.to_json, 'CONTENT_TYPE' => 'application/json'
      expect(last_response).to be_ok

      asset.reload
      expect(asset.alt_text).to eq('A beautiful photo')
    end
  end

  describe 'before the focal point migration has run' do
    let(:asset) { V7CMS::Asset.create!(asset_attributes.merge(focal_x: 0.3, focal_y: 0.4)) }

    before do
      allow(V7CMS::Asset).to receive(:focal_point_columns?).and_return(false)
      login_as(admin_user)
    end

    it 'reports null focal values in the asset JSON instead of failing' do
      get "/api/assets/#{asset.id}"

      expect(last_response).to be_ok
      expect(JSON.parse(last_response.body)).to include('focal_x' => nil, 'focal_y' => nil)
    end

    it 'lists assets' do
      asset
      get '/api/assets'

      expect(last_response).to be_ok
    end

    it 'answers 422 to a focal update, saying the database needs migrating, and changes nothing' do
      put "/api/assets/#{asset.id}", { alt_text: 'New', focal_x: 0.9, focal_y: 0.9 }.to_json, 'CONTENT_TYPE' => 'application/json'

      expect(last_response.status).to eq(422)
      expect(JSON.parse(last_response.body)['error']).to match(/migrat/i)
      expect(asset.reload.attributes.values_at('alt_text', 'focal_x', 'focal_y')).to eq([nil, 0.3, 0.4])
    end

    it 'still updates alt_text' do
      put "/api/assets/#{asset.id}", { alt_text: 'New' }.to_json, 'CONTENT_TYPE' => 'application/json'

      expect(last_response).to be_ok
      expect(asset.reload.alt_text).to eq('New')
    end
  end

  describe 'PUT /api/assets/:id focal point' do
    let(:upload_dir) { Dir.mktmpdir('v7cms_test_focal') }
    let(:asset) { V7CMS::Asset.create!(asset_attributes) }

    before do
      allow(V7CMS::Asset).to receive(:storage_adapter).and_return(
        V7CMS::Storage::LocalAdapter.new(base_path: upload_dir)
      )
      login_as(admin_user)
    end

    after { FileUtils.rm_rf(upload_dir) }

    def put_asset(body = {}, id: nil, **fields)
      id ||= asset.id
      put "/api/assets/#{id}", body.merge(fields).to_json, 'CONTENT_TYPE' => 'application/json'
    end

    it 'includes focal_x and focal_y in the asset JSON, null by default' do
      get "/api/assets/#{asset.id}"
      body = JSON.parse(last_response.body)
      expect(body).to include('focal_x' => nil, 'focal_y' => nil)
      expect(body['updated_at']).to match(/\A\d{4}-\d\d-\d\dT/)
    end

    it 'writes both coordinates even when only one differs from the row it loaded' do
      allow(V7CMS::ImageVariants).to receive(:remake_square).and_return([])
      asset.update!(focal_x: 0.5, focal_y: 0.5)
      # Another request clears the point after this one has loaded the row.
      cleared = false
      allow(V7CMS::Asset).to receive(:find_by).and_wrap_original do |find, *args, **opts|
        record = find.call(*args, **opts)
        if record && opts.key?(:id) && !cleared
          cleared = true
          V7CMS::Asset.where(id: record.id).update_all(focal_x: nil, focal_y: nil)
        end
        record
      end

      put_asset(focal_x: 0.25, focal_y: 0.5)

      expect(last_response.status).to eq(200)
      expect(asset.reload.attributes.values_at('focal_x', 'focal_y')).to eq([0.25, 0.5])
    end

    it 'saves a focal point and returns it' do
      allow(V7CMS::ImageVariants).to receive(:remake_square).and_return([])
      put_asset(focal_x: 0.25, focal_y: 0.75)
      expect(last_response).to be_ok
      expect(JSON.parse(last_response.body)).to include('focal_x' => 0.25, 'focal_y' => 0.75)
      expect(asset.reload.focal).to eq([0.25, 0.75])
    end

    it 'clears the focal point when both are null' do
      allow(V7CMS::ImageVariants).to receive(:remake_square).and_return([])
      asset.update!(focal_x: 0.1, focal_y: 0.2)
      put_asset(focal_x: nil, focal_y: nil)
      expect(last_response).to be_ok
      expect(asset.reload.focal).to be_nil
    end

    it 'leaves the focal point alone when the request does not mention it' do
      asset.update!(focal_x: 0.1, focal_y: 0.2)
      expect(V7CMS::ImageVariants).not_to receive(:remake_square)
      put_asset(alt_text: 'New alt')
      expect(last_response).to be_ok
      expect(asset.reload.focal).to eq([0.1, 0.2])
      expect(asset.alt_text).to eq('New alt')
    end

    [
      [{ focal_x: 0.5 }, 'only one coordinate'],
      [{ focal_x: nil, focal_y: 0.5 }, 'one null and one number'],
      [{ focal_x: 1.5, focal_y: 0.5 }, 'above 1'],
      [{ focal_x: 0.5, focal_y: -0.1 }, 'below 0'],
      [{ focal_x: '0.5', focal_y: '0.5' }, 'strings'],
      [{ focal_x: true, focal_y: false }, 'booleans'],
    ].each do |body, label|
      it "answers 422 and changes nothing for #{label}" do
        expect(V7CMS::ImageVariants).not_to receive(:remake_square)
        put_asset(body.merge(alt_text: 'Should not stick'))
        expect(last_response.status).to eq(422)
        expect(JSON.parse(last_response.body)['error']).to be_a(String)
        asset.reload
        expect(asset.focal).to be_nil
        expect(asset.alt_text).to be_nil
      end
    end

    it 'bumps updated_at when the focal point changes' do
      allow(V7CMS::ImageVariants).to receive(:remake_square).and_return([])
      asset.update_columns(updated_at: 2.days.ago)
      put_asset(focal_x: 0.3, focal_y: 0.3)
      expect(asset.reload.updated_at).to be > 1.minute.ago
    end

    it 'remakes only the square copy, with the new focal point' do
      expect(V7CMS::ImageVariants).to receive(:remake_square)
        .with(asset.storage_key, content_type: 'image/jpeg', focal: [0.25, 0.75])
      put_asset(focal_x: 0.25, focal_y: 0.75)
      expect(last_response).to be_ok
    end

    it 'remakes the square copy from the centre when the point is cleared' do
      asset.update!(focal_x: 0.1, focal_y: 0.2)
      expect(V7CMS::ImageVariants).to receive(:remake_square)
        .with(asset.storage_key, content_type: 'image/jpeg', focal: nil)
      put_asset(focal_x: nil, focal_y: nil)
      expect(last_response).to be_ok
    end

    it 'does not remake when the focal point is unchanged and the square exists' do
      asset.update!(focal_x: 0.1, focal_y: 0.2)
      square = File.join(upload_dir, V7CMS::ImageVariants.key_for('sq320', asset.storage_key))
      FileUtils.mkdir_p(File.dirname(square))
      File.write(square, 'present')
      expect(V7CMS::ImageVariants).not_to receive(:remake_square)
      put_asset(focal_x: 0.1, focal_y: 0.2)
      expect(last_response).to be_ok
    end

    it 'remakes on resend when the point is unchanged but the square is missing' do
      asset.update!(focal_x: 0.1, focal_y: 0.2)
      expect(V7CMS::ImageVariants).to receive(:remake_square)
        .with(asset.storage_key, content_type: 'image/jpeg', focal: [0.1, 0.2])
      put_asset(focal_x: 0.1, focal_y: 0.2)
      expect(last_response).to be_ok
    end

    it 'remakes on a resent clear when the square is missing' do
      expect(V7CMS::ImageVariants).to receive(:remake_square)
        .with(asset.storage_key, content_type: 'image/jpeg', focal: nil)
      put_asset(focal_x: nil, focal_y: nil)
      expect(last_response).to be_ok
    end

    it 'answers 422 and changes nothing for one key alone, whatever its value, even on a non-image' do
      pdf = V7CMS::Asset.create!(asset_attributes.merge(storage_key: '2025/12/one.pdf', content_type: 'application/pdf'))
      expect(V7CMS::ImageVariants).not_to receive(:remake_square)
      [[asset, { focal_x: nil }], [asset, { focal_y: 0.5 }], [pdf, { focal_x: 0.5 }], [pdf, { focal_y: nil }]].each do |target, body|
        put_asset(body.merge(alt_text: 'Should not stick'), id: target.id)
        expect(last_response.status).to eq(422)
        target.reload
        expect([target.focal, target.alt_text]).to eq([nil, nil])
      end
    end

    it 'saves the point and still succeeds when the remake raises' do
      allow(V7CMS::ImageVariants).to receive(:remake_square).and_raise(StandardError, 'boom')
      expect { put_asset(focal_x: 0.4, focal_y: 0.6) }.to output(/boom/).to_stderr
      expect(last_response).to be_ok
      expect(asset.reload.focal).to eq([0.4, 0.6])
    end

    it 'ignores a focal point on a non-image, without remaking' do
      pdf = V7CMS::Asset.create!(asset_attributes.merge(storage_key: '2025/12/doc.pdf', content_type: 'application/pdf'))
      expect(V7CMS::ImageVariants).not_to receive(:remake_square)
      put_asset({ focal_x: 0.4, focal_y: 0.6 }, id: pdf.id)
      expect(last_response).to be_ok
      expect(pdf.reload.focal).to be_nil
    end

    it 'ignores a focal point on a gif, without remaking' do
      gif = V7CMS::Asset.create!(asset_attributes.merge(storage_key: '2025/12/a.gif', content_type: 'image/gif'))
      expect(V7CMS::ImageVariants).not_to receive(:remake_square)
      put_asset({ focal_x: 0.4, focal_y: 0.6 }, id: gif.id)
      expect(last_response).to be_ok
      expect(gif.reload.focal).to be_nil
    end

    context 'with a real image' do
      before do
        skip 'ImageMagick not available' unless V7CMS::ImageVariants.available?
        path = File.join(upload_dir, asset.storage_key)
        FileUtils.mkdir_p(File.dirname(path))
        MiniMagick::Tool::Convert.new do |c|
          c.size '400x400'
          %w[red green blue yellow].each { |colour| c << "xc:#{colour}" }
          c << '+append'
          c << path
        end
        V7CMS::ImageVariants.generate(asset.storage_key, content_type: 'image/jpeg')
      end

      it 'writes a new square copy at the same URL' do
        sq = File.join(upload_dir, V7CMS::ImageVariants.key_for('sq320', asset.storage_key))
        before = File.binread(sq)
        put_asset(focal_x: 1.0, focal_y: 0.5)
        expect(last_response).to be_ok
        expect(File.binread(sq)).not_to eq(before)
        expect(JSON.parse(last_response.body)['variants']['sq320']).to eq("/upload/_sized/sq320/#{asset.storage_key}")
      end
    end
  end

  describe 'DELETE /api/assets/:id' do
    it 'requires authentication' do
      asset = V7CMS::Asset.create!(asset_attributes)

      delete "/api/assets/#{asset.id}"
      expect(last_response.status).to eq(401)
    end

    it 'deletes asset when authenticated' do
      login_as(admin_user)
      asset = V7CMS::Asset.create!(asset_attributes)

      delete "/api/assets/#{asset.id}"
      expect(last_response).to be_ok

      expect(V7CMS::Asset.find_by(id: asset.id)).to be_nil
    end

    describe 'pages already built that refer to the width copies' do
      let(:upload_dir) { Dir.mktmpdir('v7cms_test_delete') }

      before do
        allow(V7CMS::Asset).to receive(:storage_adapter).and_return(V7CMS::Storage::LocalAdapter.new(base_path: upload_dir))
        login_as(admin_user)
      end

      after { FileUtils.rm_rf(upload_dir) }

      def touch_copy(size, key)
        path = File.join(upload_dir, V7CMS::ImageVariants.key_for(size, key))
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, 'x')
      end

      it 'asks for a full static rebuild when an asset with a width copy is deleted' do
        asset = V7CMS::Asset.create!(asset_attributes)
        touch_copy('w480', asset.storage_key)
        expect(V7CMS::StaticSite).to receive(:build_all).once

        delete "/api/assets/#{asset.id}"
        expect(last_response).to be_ok
      end

      it 'requests nothing when the asset has no width copy, even with a square copy' do
        asset = V7CMS::Asset.create!(asset_attributes)
        touch_copy('sq320', asset.storage_key)
        expect(V7CMS::StaticSite).not_to receive(:build_all)
        expect(V7CMS::StaticSite).not_to receive(:build)

        delete "/api/assets/#{asset.id}"
        expect(last_response).to be_ok
      end

      it 'requests nothing for an asset with no copies at all' do
        asset = V7CMS::Asset.create!(asset_attributes.merge(storage_key: '2025/12/doc.pdf', content_type: 'application/pdf'))
        expect(V7CMS::StaticSite).not_to receive(:build_all)

        delete "/api/assets/#{asset.id}"
        expect(last_response).to be_ok
      end
    end

    context 'with a real image and a remake in progress' do
      let(:upload_dir) { Dir.mktmpdir('v7cms_test_delete_race') }

      before do
        skip 'ImageMagick not available' unless V7CMS::ImageVariants.available?
        allow(V7CMS::Asset).to receive(:storage_adapter).and_return(V7CMS::Storage::LocalAdapter.new(base_path: upload_dir))
        login_as(admin_user)
      end

      after { FileUtils.rm_rf(upload_dir) }

      def store_image(key)
        path = File.join(upload_dir, key)
        FileUtils.mkdir_p(File.dirname(path))
        MiniMagick::Tool::Convert.new do |c|
          c.size '1600x400'
          c << 'gradient:red-blue'
          c << path
        end
        V7CMS::ImageVariants.generate(key, content_type: 'image/jpeg')
      end

      # True concurrency cannot be made deterministic, so the two orders are
      # tested separately. First: the delete arrives while the remake holds the
      # lock and is converting. The lock is per thread re-entrant, so the route
      # runs inside the remake's conversion step and the remake then finds the
      # original gone.
      it 'leaves neither the original nor copies when the delete lands in the middle of a remake' do
        asset = V7CMS::Asset.create!(asset_attributes.merge(content_type: 'image/jpeg', width: 1600, height: 400))
        store_image(asset.storage_key)
        allow(V7CMS::ImageVariants).to receive(:write_copy).and_wrap_original do |original, *args|
          delete "/api/assets/#{asset.id}"
          original.call(*args)
        end

        V7CMS::ImageVariants.remake_square(asset.storage_key, content_type: 'image/jpeg', focal: [0.0, 0.5])

        expect(File.exist?(File.join(upload_dir, asset.storage_key))).to be(false)
        expect(V7CMS::ImageVariants.existing(asset.storage_key)).to eq({})
        expect(Dir.glob(File.join(upload_dir, '_sized/**/*')).select { |f| File.file?(f) && !f.include?('/.locks/') }).to eq([])
      end

      # Second order: the delete ran first, then the remake gets the lock.
      it 'lets a remake that runs after the delete write nothing' do
        asset = V7CMS::Asset.create!(asset_attributes.merge(content_type: 'image/jpeg', width: 1600, height: 400))
        store_image(asset.storage_key)

        delete "/api/assets/#{asset.id}"
        V7CMS::ImageVariants.remake_square(asset.storage_key, content_type: 'image/jpeg', focal: [0.0, 0.5])

        expect(V7CMS::ImageVariants.existing(asset.storage_key)).to eq({})
      end

      it 'takes the key lock around removing the original' do
        asset = V7CMS::Asset.create!(asset_attributes.merge(content_type: 'image/jpeg', width: 1600, height: 400))
        store_image(asset.storage_key)
        held = nil
        adapter = V7CMS::Asset.storage_adapter
        allow(adapter).to receive(:delete).and_wrap_original do |original, *args|
          File.open(V7CMS::ImageVariants.lock_path(asset.storage_key), File::RDWR | File::CREAT) do |f|
            held = f.flock(File::LOCK_EX | File::LOCK_NB)
          end
          original.call(*args)
        end

        delete "/api/assets/#{asset.id}"
        expect(held).to be(false)
      end
    end
  end

  describe 'POST /api/assets (multipart upload)' do
    let(:upload_dir) { Dir.mktmpdir('v7cms_test_uploads') }

    before do
      allow(V7CMS::Asset).to receive(:storage_adapter).and_return(
        V7CMS::Storage::LocalAdapter.new(base_path: upload_dir)
      )
    end

    after { FileUtils.rm_rf(upload_dir) }

    it 'requires authentication' do
      post '/api/assets'
      expect(last_response.status).to eq(401)
    end

    it 'rejects request without file' do
      login_as(admin_user)
      post '/api/assets'
      expect(last_response.status).to eq(400)
      expect(JSON.parse(last_response.body)['error']).to include('No file')
    end

    it 'accepts multipart file upload' do
      login_as(admin_user)
      tempfile = Tempfile.new(['test', '.jpg'])
      tempfile.binmode
      tempfile.write("\xFF\xD8\xFF\xE0") # minimal JPEG header
      tempfile.rewind
      file = Rack::Test::UploadedFile.new(tempfile.path, 'image/jpeg')
      post '/api/assets', file: file
      expect(last_response.status).to eq(201)
    ensure
      tempfile&.close!
    end

    context 'with a real image' do
      include OrientedImage

      let(:image_path) { File.join(upload_dir, 'source.jpg') }

      before do
        skip 'ImageMagick not available' unless V7CMS::ImageVariants.available?
        login_as(admin_user)
        MiniMagick::Tool::Convert.new do |c|
          c.size '1600x900'
          c << 'gradient:red-blue'
          c << image_path
        end
      end

      def upload_image
        post '/api/assets', file: Rack::Test::UploadedFile.new(image_path, 'image/jpeg', true, original_filename: 'big.jpg')
        JSON.parse(last_response.body)
      end

      it 'includes variants in the response and writes them under _sized' do
        body = upload_image
        expect(last_response.status).to eq(201)
        expect(body['variants'].keys).to contain_exactly('w480', 'w960', 'w1280', 'sq320')
        expect(body['variants']['w480']).to eq("/upload/_sized/w480/#{body['url'].delete_prefix('/upload/')}")
        expect(File.file?(File.join(upload_dir, body['variants']['w480'].delete_prefix('/upload/')))).to be(true)
      end

      it 'stores displayed dimensions and decides copies from them for an oriented photo' do
        # stored 1600x700 with orientation 6 is displayed 700x1600
        write_oriented_jpeg(image_path, '1600x700')
        body = upload_image
        expect(last_response.status).to eq(201)
        expect(body['width']).to eq(700)
        expect(body['height']).to eq(1600)
        expect(V7CMS::Asset.find(body['id']).slice(:width, :height).values).to eq([700, 1600])
        expect(body['variants'].keys).to contain_exactly('w480', 'sq320')
      end

      it 'still answers 201 with empty variants when copies cannot be made' do
        allow(ImageProcessing::MiniMagick).to receive(:source).and_raise(StandardError, 'boom')
        body = nil
        expect { body = upload_image }.to output(/boom/).to_stderr
        expect(last_response.status).to eq(201)
        expect(body['variants']).to eq({})
      end

      it 'replaces stale copies already sitting at the new key' do
        stale = File.join(upload_dir, V7CMS::ImageVariants.key_for('w480', "#{Time.now.strftime('%Y/%m')}/big.jpg"))
        FileUtils.mkdir_p(File.dirname(stale))
        File.binwrite(stale, 'stale')

        body = upload_image
        expect(body['variants']).to include('w480')
        expect(FastImage.size(stale)).to eq([480, 270])
      end

      describe 'copies left at the new key by an earlier file' do
        let(:dated) { Time.now.strftime('%Y/%m') }

        def plant_stale(name)
          V7CMS::ImageVariants.sizes.map do |size|
            path = File.join(upload_dir, V7CMS::ImageVariants.key_for(size, "#{dated}/#{name}"))
            FileUtils.mkdir_p(File.dirname(path))
            File.binwrite(path, 'stale')
            path
          end
        end

        it 'removes the ones the new image does not qualify for, such as an old square under 320 px' do
          stale = plant_stale('big.jpg')
          MiniMagick::Tool::Convert.new { |c| c.size('300x200') && (c << 'gradient:red-blue') && (c << image_path) }

          body = upload_image
          expect(last_response.status).to eq(201)
          expect(body['variants']).to eq({})
          expect(stale.map { |path| File.exist?(path) }).to all(be(false))
        end

        it 'removes them when the new file is a gif' do
          stale = plant_stale('big.gif')
          MiniMagick::Tool::Convert.new { |c| c.size('800x600') && (c << 'gradient:red-blue') && (c << File.join(upload_dir, 'big.gif')) }
          post '/api/assets', file: Rack::Test::UploadedFile.new(File.join(upload_dir, 'big.gif'), 'image/gif')

          expect(last_response.status).to eq(201)
          expect(stale.map { |path| File.exist?(path) }).to all(be(false))
        end

        it 'removes them when generating fails' do
          stale = plant_stale('big.jpg')
          allow(ImageProcessing::MiniMagick).to receive(:source).and_raise(StandardError, 'boom')

          expect { upload_image }.to output(/boom/).to_stderr
          expect(last_response.status).to eq(201)
          expect(stale.map { |path| File.exist?(path) }).to all(be(false))
        end

        it 'removes them when ImageMagick is not available' do
          stale = plant_stale('big.jpg')
          allow(V7CMS::ImageVariants).to receive(:available?).and_return(false)

          body = upload_image
          expect(last_response.status).to eq(201)
          expect(body['variants']).to eq({})
          expect(stale.map { |path| File.exist?(path) }).to all(be(false))
        end
      end

      it 'gives no copies, and still answers 201, for a text file uploaded as an image' do
        File.write(image_path, 'just some text')
        body = upload_image
        expect(last_response.status).to eq(201)
        expect(body['variants']).to eq({})
      end

      it 'deletes the copies with the asset' do
        body = upload_image
        copy = File.join(upload_dir, body['variants']['w480'].delete_prefix('/upload/'))
        expect(File.file?(copy)).to be(true)

        delete "/api/assets/#{body['id']}"
        expect(last_response).to be_ok
        expect(File.exist?(copy)).to be(false)
        expect(Dir.children(File.join(upload_dir, '_sized'))).to eq(['.locks'])
      end
    end

    it 'removes copies left at the new key even for a file type that gets none' do
      login_as(admin_user)
      stale = File.join(upload_dir, V7CMS::ImageVariants.key_for('w480', "#{Time.now.strftime('%Y/%m')}/doc.pdf"))
      FileUtils.mkdir_p(File.dirname(stale))
      File.binwrite(stale, 'stale')
      pdf = Tempfile.new(['doc', '.pdf'])
      pdf.write('%PDF-1.4')
      pdf.rewind
      post '/api/assets', file: Rack::Test::UploadedFile.new(pdf.path, 'application/pdf', true, original_filename: 'doc.pdf')

      expect(last_response.status).to eq(201)
      expect(File.exist?(stale)).to be(false)
    ensure
      pdf&.close!
    end

    it 'returns empty variants for a non-image upload' do
      login_as(admin_user)
      pdf = Tempfile.new(['doc', '.pdf'])
      pdf.write('%PDF-1.4')
      pdf.rewind
      post '/api/assets', file: Rack::Test::UploadedFile.new(pdf.path, 'application/pdf')
      expect(JSON.parse(last_response.body)['variants']).to eq({})
    ensure
      pdf&.close!
    end
  end

  describe 'GET /upload/*' do
    let(:temp_dir) { Dir.mktmpdir('v7cms_test_uploads') }

    before do
      # Set up test upload directory
      allow(V7CMS::Asset).to receive(:storage_adapter).and_return(
        V7CMS::Storage::LocalAdapter.new(base_path: temp_dir)
      )
    end

    after { FileUtils.rm_rf(temp_dir) }

    it 'serves existing file' do
      FileUtils.mkdir_p(File.join(temp_dir, '2025/12'))
      File.write(File.join(temp_dir, '2025/12/test.txt'), 'Hello World')

      get '/upload/2025/12/test.txt'
      expect(last_response).to be_ok
      expect(last_response.body).to eq('Hello World')
    end

    it 'returns 404 for non-existent file' do
      get '/upload/2025/12/nonexistent.txt'
      expect(last_response.status).to eq(404)
    end

    it 'serves sized copies' do
      FileUtils.mkdir_p(File.join(temp_dir, '_sized/w480/2025/12'))
      File.binwrite(File.join(temp_dir, '_sized/w480/2025/12/test.jpg'), 'copy')

      get '/upload/_sized/w480/2025/12/test.jpg'
      expect(last_response).to be_ok
      expect(last_response.body).to eq('copy')
    end

    it 'ignores resize query parameters and returns the original bytes' do
      FileUtils.mkdir_p(File.join(temp_dir, '2025/12'))
      File.binwrite(File.join(temp_dir, '2025/12/test.jpg'), 'original bytes')

      get '/upload/2025/12/test.jpg', w: 200, h: 200, fit: 'crop'
      expect(last_response.body).to eq('original bytes')
      expect(Dir.exist?(File.join(temp_dir, '.cache'))).to be(false)
    end

    it 'returns 404 for a directory' do
      FileUtils.mkdir_p(File.join(temp_dir, '2025/12'))
      get '/upload/2025/12'
      expect(last_response.status).to eq(404)
    end

    it 'returns 404 for a path containing a NUL byte' do
      get '/upload/2025/12/test%00.jpg'
      expect(last_response.status).to eq(404)
    end

    it 'returns 404 for a file whose name starts with a dot, such as a temporary copy' do
      FileUtils.mkdir_p(File.join(temp_dir, '_sized/w480/2025/12'))
      File.binwrite(File.join(temp_dir, '_sized/w480/2025/12/.abc123.tmp.jpg'), 'partial')

      get '/upload/_sized/w480/2025/12/.abc123.tmp.jpg'
      expect(last_response.status).to eq(404)
    end

    it 'returns 404 for a segment that starts with a tilde' do
      get '/upload/~nosuchuser9/a.jpg'
      expect(last_response.status).to eq(404)
      get '/upload/~/a.jpg'
      expect(last_response.status).to eq(404)
      get '/upload/2025/~x/a.jpg'
      expect(last_response.status).to eq(404)
    end

    it 'returns 404 for a path that escapes the upload directory' do
      File.write(File.join(File.dirname(temp_dir), 'secret-v7cms.txt'), 'secret')
      get '/upload/%2e%2e/secret-v7cms.txt'
      expect(last_response.status).to eq(404)
      get '/upload/../secret-v7cms.txt'
      expect(last_response.status).to eq(404)
    ensure
      FileUtils.rm_f(File.join(File.dirname(temp_dir), 'secret-v7cms.txt'))
    end

    it 'sets correct content type for images' do
      FileUtils.mkdir_p(File.join(temp_dir, '2025/12'))
      # Create a minimal valid JPEG file header
      File.binwrite(File.join(temp_dir, '2025/12/test.jpg'), "\xFF\xD8\xFF\xE0")

      get '/upload/2025/12/test.jpg'
      expect(last_response.content_type).to include('image/jpeg')
    end
  end
end

# frozen_string_literal: true

require 'swagger/blocks'

class PagePaths
  include Swagger::Blocks

  swagger_path '/api/pages' do
    operation :get do
      key :summary, 'List pages'
      key :description, 'Returns a paginated list of pages with hierarchical information. Requires an admin login. By default returns only published pages; set include_drafts to include unpublished ones.'
      key :operationId, 'listPages'
      security do
        key :adminSession, []
      end
      key :tags, ['Pages']

      parameter do
        key :name, :include_drafts
        key :in, :query
        key :description, 'Include unpublished pages'
        key :required, false
        schema do
          key :type, :boolean
        end
      end
      parameter do
        key :name, :parent_id
        key :in, :query
        key :description, 'Filter by parent page ID (use "null" for top-level pages)'
        key :required, false
        schema do
          key :type, :string
        end
      end
      parameter do
        key :name, :limit
        key :in, :query
        key :description, 'Number of pages to return (default: 20, max: 100)'
        key :required, false
        schema do
          key :type, :integer
          key :default, 20
          key :maximum, 100
        end
      end
      parameter do
        key :name, :offset
        key :in, :query
        key :description, 'Number of pages to skip'
        key :required, false
        schema do
          key :type, :integer
          key :default, 0
        end
      end

      response 200 do
        key :description, 'List of pages with pagination'
        content 'application/json' do
          schema do
            key :'$ref', :PageList
          end
        end
      end
      response 401 do
        key :description, 'Unauthorized'
        content 'application/json' do
          schema do
            key :'$ref', :Error
          end
        end
      end
    end

    operation :post do
      key :summary, 'Create page'
      key :description, 'Create a new page. Requires authentication.'
      key :operationId, 'createPage'
      security do
        key :adminSession, []
      end
      key :tags, ['Pages']

      request_body do
        key :required, true
        content 'application/json' do
          schema do
            key :'$ref', :PageInput
          end
        end
      end

      response 201 do
        key :description, 'Page created successfully'
        content 'application/json' do
          schema do
            key :'$ref', :Page
          end
        end
      end
      response 401 do
        key :description, 'Unauthorized'
        content 'application/json' do
          schema do
            key :'$ref', :Error
          end
        end
      end
      response 422 do
        key :description, 'Validation error'
        content 'application/json' do
          schema do
            key :'$ref', :Error
          end
        end
      end
    end
  end

  swagger_path '/api/pages/{id}' do
    operation :get do
      key :summary, 'Get page'
      key :description, 'Get a single page by ID or slug. Requires an admin login.'
      key :operationId, 'getPage'
      security do
        key :adminSession, []
      end
      key :tags, ['Pages']

      parameter do
        key :name, :id
        key :in, :path
        key :description, 'Page ID or slug'
        key :required, true
        schema do
          key :type, :string
        end
      end

      response 200 do
        key :description, 'Page details with breadcrumbs'
        content 'application/json' do
          schema do
            key :'$ref', :Page
          end
        end
      end
      response 401 do
        key :description, 'Unauthorized'
        content 'application/json' do
          schema do
            key :'$ref', :Error
          end
        end
      end
      response 404 do
        key :description, 'Page not found'
        content 'application/json' do
          schema do
            key :'$ref', :Error
          end
        end
      end
    end

    operation :put do
      key :summary, 'Update page'
      key :description, 'Update an existing page. Requires authentication.'
      key :operationId, 'updatePage'
      security do
        key :adminSession, []
      end
      key :tags, ['Pages']

      parameter do
        key :name, :id
        key :in, :path
        key :description, 'Page ID'
        key :required, true
        schema do
          key :type, :integer
        end
      end

      request_body do
        key :required, true
        content 'application/json' do
          schema do
            key :'$ref', :PageInput
          end
        end
      end

      response 200 do
        key :description, 'Page updated successfully'
        content 'application/json' do
          schema do
            key :'$ref', :Page
          end
        end
      end
      response 401 do
        key :description, 'Unauthorized'
        content 'application/json' do
          schema do
            key :'$ref', :Error
          end
        end
      end
      response 404 do
        key :description, 'Page not found'
        content 'application/json' do
          schema do
            key :'$ref', :Error
          end
        end
      end
      response 422 do
        key :description, 'Validation error'
        content 'application/json' do
          schema do
            key :'$ref', :Error
          end
        end
      end
    end

    operation :delete do
      key :summary, 'Delete page'
      key :description, 'Delete a page and all its children. Requires authentication.'
      key :operationId, 'deletePage'
      security do
        key :adminSession, []
      end
      key :tags, ['Pages']

      parameter do
        key :name, :id
        key :in, :path
        key :description, 'Page ID'
        key :required, true
        schema do
          key :type, :integer
        end
      end

      response 200 do
        key :description, 'Page deleted successfully'
        content 'application/json' do
          schema do
            key :'$ref', :Success
          end
        end
      end
      response 401 do
        key :description, 'Unauthorized'
        content 'application/json' do
          schema do
            key :'$ref', :Error
          end
        end
      end
      response 404 do
        key :description, 'Page not found'
        content 'application/json' do
          schema do
            key :'$ref', :Error
          end
        end
      end
    end
  end

  swagger_path '/api/pages/{id}/status' do
    operation :put do
      key :summary, 'Update page status'
      key :description, 'Update the status of a page (draft or ready). Requires authentication.'
      key :operationId, 'updatePageStatus'
      security do
        key :adminSession, []
      end
      key :tags, ['Pages']

      parameter do
        key :name, :id
        key :in, :path
        key :description, 'Page ID'
        key :required, true
        schema do
          key :type, :integer
        end
      end

      request_body do
        key :required, true
        content 'application/json' do
          schema do
            key :type, :object
            key :required, [:status]
            property :status do
              key :type, :string
              key :enum, %w[draft ready]
              key :description, 'New status for the page'
            end
          end
        end
      end

      response 200 do
        key :description, 'Page status updated successfully'
        content 'application/json' do
          schema do
            key :'$ref', :Page
          end
        end
      end
      response 401 do
        key :description, 'Unauthorized'
        content 'application/json' do
          schema do
            key :'$ref', :Error
          end
        end
      end
      response 404 do
        key :description, 'Page not found'
        content 'application/json' do
          schema do
            key :'$ref', :Error
          end
        end
      end
      response 422 do
        key :description, 'Invalid status value'
        content 'application/json' do
          schema do
            key :'$ref', :Error
          end
        end
      end
    end
  end

  swagger_path '/api/pages/{id}/publish' do
    operation :post do
      key :summary, 'Publish page'
      key :description, 'Publish a page, creating a new version. Requires authentication.'
      key :operationId, 'publishPage'
      security do
        key :adminSession, []
      end
      key :tags, ['Pages']

      parameter do
        key :name, :id
        key :in, :path
        key :description, 'Page ID'
        key :required, true
        schema do
          key :type, :integer
        end
      end

      response 200 do
        key :description, 'Page published successfully'
        content 'application/json' do
          schema do
            key :'$ref', :Page
          end
        end
      end
      response 401 do
        key :description, 'Unauthorized'
        content 'application/json' do
          schema do
            key :'$ref', :Error
          end
        end
      end
      response 404 do
        key :description, 'Page not found'
        content 'application/json' do
          schema do
            key :'$ref', :Error
          end
        end
      end
      response 422 do
        key :description, 'Page cannot be published (validation error)'
        content 'application/json' do
          schema do
            key :'$ref', :Error
          end
        end
      end
    end
  end

  swagger_path '/api/pages/{id}/unpublish' do
    operation :post do
      key :summary, 'Unpublish page'
      key :description, 'Unpublish a page, removing it from public view. Requires authentication.'
      key :operationId, 'unpublishPage'
      security do
        key :adminSession, []
      end
      key :tags, ['Pages']

      parameter do
        key :name, :id
        key :in, :path
        key :description, 'Page ID'
        key :required, true
        schema do
          key :type, :integer
        end
      end

      response 200 do
        key :description, 'Page unpublished successfully'
        content 'application/json' do
          schema do
            key :'$ref', :Page
          end
        end
      end
      response 401 do
        key :description, 'Unauthorized'
        content 'application/json' do
          schema do
            key :'$ref', :Error
          end
        end
      end
      response 404 do
        key :description, 'Page not found'
        content 'application/json' do
          schema do
            key :'$ref', :Error
          end
        end
      end
      response 422 do
        key :description, 'Page is not published'
        content 'application/json' do
          schema do
            key :'$ref', :Error
          end
        end
      end
    end
  end
end

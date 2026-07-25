# frozen_string_literal: true

require "test_helper"

# Ported from spec/controllers/api/v2/covers_controller_spec.rb (#5801 item 12).
# Same shape as the api/v2/thumbnails port (#6134): Doorkeeper OAuth via the
# `access_token` param (no Devise), JSON body assertions, and the two
# "authorized oauth v1 api method" shared examples inlined as explicit
# unauthenticated (401) / wrong-scope (403) tests.
#
# ActiveStorage covers stay on create_asset_preview + AssetPreviewAnalysisStub
# rather than YAML fixtures — blob attachments are a poor fit for static rows.
# The URL-based create path replays the original RSpec VCR cassette.
class Api::V2::CoversControllerTest < ActionController::TestCase
  tests Api::V2::CoversController

  setup do
    # Disk service #url needs url_options; this API controller doesn't include
    # ActiveStorage::SetCurrent, and the value test_helper sets is cleared when
    # the request is processed. Stub the reader so it survives that reset.
    ActiveStorage::Current.stubs(:url_options).returns(protocol: "https", host: "localhost", port: nil)

    @user = create_user
    @app = create_oauth_application(owner: create_user)
    @product = create_product(user: @user)
  end

  # --- POST create ------------------------------------------------------------

  test "POST create errors out when the request is not authenticated" do
    get :create, params: { link_id: @product.external_id }

    assert_equal 401, response.status
    assert_empty response.body.strip
  end

  test "POST create errors out for a token without the edit_products scope" do
    token = create_doorkeeper_access_token(application: @app, resource_owner_id: @user.id, scopes: "view_public view_sales")
    get :create, params: { link_id: @product.external_id, access_token: token.token }

    assert_equal 403, response.status
    assert_empty response.body.strip
  end

  test "POST create adds a file-based cover from signed_blob_id" do
    blob = uploaded_blob("kFDzu.png")

    post :create, params: edit_products_params(signed_blob_id: blob.signed_id)

    assert_response :success
    body = response.parsed_body
    assert_equal true, body["success"]
    assert body["covers"].is_a?(Array)
    assert_equal 1, body["covers"].length
    assert body["main_cover_id"].present?
    assert_equal 1, @product.reload.asset_previews.alive.count
  end

  test "POST create adds a URL-based cover" do
    VCR.use_cassette("Api_V2_CoversController/POST_create_/when_logged_in_with_edit_products_scope/adds_a_URL-based_cover") do
      post :create, params: edit_products_params(url: "https://www.youtube.com/watch?v=qKebcV1jv3A")
    end

    assert_response :success
    body = response.parsed_body
    assert_equal true, body["success"]
    assert body["covers"].is_a?(Array)
    assert_equal 1, body["covers"].length
    assert_equal 1, @product.reload.asset_previews.alive.count
  end

  test "POST create returns error for invalid signed_blob_id" do
    post :create, params: edit_products_params(signed_blob_id: "invalid-blob-id")

    body = response.parsed_body
    assert_equal false, body["success"]
    assert_equal "The signed_blob_id is invalid or expired.", body["message"]
  end

  test "POST create returns a descriptive error for an unsupported file type" do
    blob = uploaded_blob("webp_image.webp", content_type: "image/webp")

    post :create, params: edit_products_params(signed_blob_id: blob.signed_id)

    body = response.parsed_body
    assert_equal false, body["success"]
    assert_equal "Cover must be an image (JPEG, PNG, GIF) or a video.", body["message"]
  end

  test "POST create returns the correct main_cover_id when covers already exist" do
    existing_cover = create_asset_preview(link: @product)
    blob = uploaded_blob("kFDzu.png")

    post :create, params: edit_products_params(signed_blob_id: blob.signed_id)

    assert_response :success
    body = response.parsed_body
    assert_equal true, body["success"]
    assert_equal 2, body["covers"].length
    assert_equal existing_cover.guid, body["main_cover_id"]
  end

  test "POST create returns error when neither signed_blob_id nor url is provided" do
    post :create, params: edit_products_params

    body = response.parsed_body
    assert_equal false, body["success"]
    assert_equal "Please provide a signed_blob_id or url.", body["message"]
  end

  test "POST create respects the maximum cover count" do
    Link::MAX_PREVIEW_COUNT.times do
      create_asset_preview(link: @product)
    end
    blob = uploaded_blob("kFDzu.png")

    post :create, params: edit_products_params(signed_blob_id: blob.signed_id)

    body = response.parsed_body
    assert_equal false, body["success"]
    assert_includes body["message"], "limit of #{Link::MAX_PREVIEW_COUNT} previews"
  end

  test "POST create grants access with the account scope" do
    blob = uploaded_blob("kFDzu.png")

    token = create_doorkeeper_access_token(application: @app, resource_owner_id: @user.id, scopes: "account")
    post :create, params: { link_id: @product.external_id, access_token: token.token, signed_blob_id: blob.signed_id }

    assert_response :success
  end

  # --- DELETE destroy ---------------------------------------------------------

  test "DELETE destroy errors out when the request is not authenticated" do
    cover = create_asset_preview(link: @product)

    get :destroy, params: { link_id: @product.external_id, id: cover.guid }

    assert_equal 401, response.status
    assert_empty response.body.strip
  end

  test "DELETE destroy errors out for a token without the edit_products scope" do
    cover = create_asset_preview(link: @product)
    token = create_doorkeeper_access_token(application: @app, resource_owner_id: @user.id, scopes: "view_public view_sales")

    get :destroy, params: { link_id: @product.external_id, id: cover.guid, access_token: token.token }

    assert_equal 403, response.status
    assert_empty response.body.strip
  end

  test "DELETE destroy deletes the cover" do
    cover = create_asset_preview(link: @product)

    delete :destroy, params: edit_products_params(id: cover.guid)

    assert_response :success
    body = response.parsed_body
    assert_equal true, body["success"]
    assert body["covers"].is_a?(Array)
    assert_equal 0, body["covers"].length
    assert_equal 0, @product.reload.asset_previews.alive.count
  end

  test "DELETE destroy returns the remaining covers and main_cover_id after deletion" do
    cover = create_asset_preview(link: @product)
    second_cover = create_asset_preview(link: @product)

    delete :destroy, params: edit_products_params(id: cover.guid)

    assert_response :success
    body = response.parsed_body
    assert_equal true, body["success"]
    assert_equal 1, body["covers"].length
    assert_equal second_cover.guid, body["main_cover_id"]
  end

  test "DELETE destroy returns error when cover is not found" do
    create_asset_preview(link: @product)

    delete :destroy, params: edit_products_params(id: "nonexistent")

    body = response.parsed_body
    assert_equal false, body["success"]
    assert_equal "The cover was not found.", body["message"]
  end

  private
    # Params carrying an edit_products-scoped token for the standard user, the
    # scope the create/destroy actions require.
    def edit_products_params(extra = {})
      token = create_doorkeeper_access_token(application: @app, resource_owner_id: @user.id, scopes: "edit_products")
      { link_id: @product.external_id, access_token: token.token }.merge(extra)
    end

    def uploaded_blob(fixture_name, content_type: "image/png")
      blob = ActiveStorage::Blob.create_and_upload!(
        io: Rack::Test::UploadedFile.new(Rails.root.join("spec", "support", "fixtures", fixture_name), content_type),
        filename: fixture_name
      )
      # Inject analyzer metadata for known asset_preview fixtures (same fast
      # path as create_asset_preview). Unknown files (webp) hit the real
      # analyzer so unsupported-type coverage stays honest.
      if (metadata = AssetPreviewAnalysisStub::KNOWN_METADATA[fixture_name])
        blob.update!(metadata: blob.metadata.merge(metadata))
      else
        blob.analyze
      end
      blob
    end
end

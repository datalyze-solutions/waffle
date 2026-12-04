defmodule WaffleTest.Storage.S3UrlBuilder do
  use ExUnit.Case, async: false

  alias Waffle.Storage.S3

  defmodule TestUrlBuilder do
    def build(s3_key, bucket, options) do
      send(self(), {:url_builder_called, s3_key, bucket, options})
      "https://stub.example/#{bucket}/#{s3_key}"
    end
  end

  defmodule NilUrlBuilder do
    def build(_s3_key, _bucket, _options), do: nil
  end

  defmodule Definition do
    use Waffle.Definition

    def bucket, do: "test-bucket"
    def storage_dir(_, _), do: "uploads"
    def asset_host, do: "https://example.com"
  end

  setup do
    Application.ensure_all_started(:ex_aws)
    :ok
  end

  defp with_env(app, key, value, fun) do
    previous = Application.get_env(app, key, :nothing)

    Application.put_env(app, key, value)
    fun.()

    case previous do
      :nothing -> Application.delete_env(app, key)
      _ -> Application.put_env(app, key, previous)
    end
  end

  test "signed url delegates to the configured url_builder" do
    with_env(:waffle, :s3, [url_builder: {TestUrlBuilder, :build}], fn ->
      options = [signed: true, expires_in: 60]

      url =
        S3.url(Definition, :original, {%{file_name: "key.json"}, :scope}, options)

      assert url == "https://stub.example/test-bucket/uploads/key.json"
      assert_received {:url_builder_called, "uploads/key.json", "test-bucket", ^options}
    end)
  end

  test "unsigned url delegates to the configured url_builder" do
    with_env(:waffle, :s3, [url_builder: {TestUrlBuilder, :build}], fn ->
      url = S3.url(Definition, :original, {%{file_name: "key.json"}, :scope}, [])

      assert url == "https://stub.example/test-bucket/uploads/key.json"
      assert_received {:url_builder_called, "uploads/key.json", "test-bucket", []}
    end)
  end

  test "a nil result from the url_builder is passed through as nil" do
    with_env(:waffle, :s3, [url_builder: {NilUrlBuilder, :build}], fn ->
      assert S3.url(Definition, :original, {%{file_name: "key.json"}, :scope}, signed: true) ==
               nil
    end)
  end

  test "without url_builder the default behaviour is unchanged" do
    with_env(:waffle, :s3, [], fn ->
      unsigned = S3.url(Definition, :original, {%{file_name: "key.json"}, :scope}, [])
      assert unsigned == "https://example.com/uploads/key.json"

      with_env(:waffle, :virtual_host, false, fn ->
        with_env(:ex_aws, :access_key_id, "dummy", fn ->
          with_env(:ex_aws, :secret_access_key, "dummy", fn ->
            signed =
              S3.url(Definition, :original, {%{file_name: "key.json"}, :scope}, signed: true)

            assert signed =~ "https://"
            assert signed =~ "test-bucket"
            assert signed =~ "uploads/key.json"
            assert signed =~ "X-Amz-Credential=dummy"
          end)
        end)
      end)
    end)
  end
end

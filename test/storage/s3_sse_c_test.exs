defmodule WaffleTest.Storage.S3SSECTest do
  use ExUnit.Case, async: false

  import Mock

  alias Waffle.Storage.S3

  defmodule Definition do
    use Waffle.Definition

    # 32-byte AES-256 customer key, generated once per test run
    @key :crypto.strong_rand_bytes(32)

    def sse_c_key_b64, do: Base.encode64(@key)

    def sse_c_key_md5_b64, do: Base.encode64(:crypto.hash(:md5, @key))

    def s3_object_headers(_, _) do
      [
        encryption: [
          customer_algorithm: "AES256",
          customer_key: sse_c_key_b64(),
          customer_key_md5: sse_c_key_md5_b64()
        ]
      ]
    end
  end

  defmodule DefinitionWithoutEncryption do
    use Waffle.Definition
  end

  @sse_c_headers [
    "x-amz-server-side-encryption-customer-algorithm",
    "x-amz-server-side-encryption-customer-key",
    "x-amz-server-side-encryption-customer-key-md5"
  ]

  setup do
    Application.ensure_all_started(:ex_aws)

    previous_bucket = Application.get_env(:waffle, :bucket)
    Application.put_env(:waffle, :bucket, "sse-c-test-bucket")

    on_exit(fn ->
      case previous_bucket do
        nil -> Application.delete_env(:waffle, :bucket)
        other -> Application.put_env(:waffle, :bucket, other)
      end
    end)

    :ok
  end

  defp temp_file_path do
    name = :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)
    path = Path.join(System.tmp_dir(), "waffle-s3-sse-c-#{name}.bin")
    File.write!(path, String.duplicate("a", 1024))
    path
  end

  test_with_mock "binary upload sends SSE-C headers in the put_object request", ExAws,
    request: fn operation ->
      send(self(), {:s3_operation, operation})
      {:ok, %{status_code: 200}}
    end do
    file = %Waffle.File{file_name: "a.png", binary: "secret content"}

    assert {:ok, "a.png"} == S3.put(Definition, :original, {file, nil})

    assert_received {:s3_operation,
                     %ExAws.Operation.S3{
                       http_method: :put,
                       bucket: "sse-c-test-bucket",
                       path: "uploads/a.png",
                       body: "secret content",
                       headers: headers
                     }}

    assert headers["x-amz-server-side-encryption-customer-algorithm"] == "AES256"
    assert headers["x-amz-server-side-encryption-customer-key"] == Definition.sse_c_key_b64()

    assert headers["x-amz-server-side-encryption-customer-key-md5"] ==
             Definition.sse_c_key_md5_b64()
  end

  test_with_mock "multipart file upload passes the SSE-C options to ExAws.S3.Upload", ExAws,
    request: fn operation ->
      send(self(), {:s3_operation, operation})
      {:ok, :done}
    end do
    path = temp_file_path()
    on_exit(fn -> File.rm(path) end)
    file = %Waffle.File{path: path, file_name: "a.png"}

    assert {:ok, "a.png"} == S3.put(Definition, :original, {file, nil})

    assert_received {:s3_operation,
                     %ExAws.S3.Upload{
                       bucket: "sse-c-test-bucket",
                       path: "uploads/a.png",
                       opts: opts
                     }}

    assert opts[:encryption] == [
             customer_algorithm: "AES256",
             customer_key: Definition.sse_c_key_b64(),
             customer_key_md5: Definition.sse_c_key_md5_b64()
           ]
  end

  test_with_mock "without :encryption no SSE-C headers are sent", ExAws,
    request: fn operation ->
      send(self(), {:s3_operation, operation})
      {:ok, %{status_code: 200}}
    end do
    file = %Waffle.File{file_name: "a.png", binary: "plain content"}

    assert {:ok, "a.png"} == S3.put(DefinitionWithoutEncryption, :original, {file, nil})

    assert_received {:s3_operation, %ExAws.Operation.S3{headers: headers}}

    refute Enum.any?(@sse_c_headers, fn name -> Map.has_key?(headers, name) end)
  end
end

# frozen_string_literal: true

require "test_helper"
require "compressor"

class ClientTest < Minitest::Test
  include StubbedAPI

  def png
    @png ||= Tempfile.new(["photo", ".png"]).tap do |file|
      file.binmode
      file.write("PNGDATA")
      file.flush
    end
  end

  # Runs the block with an empty configuration, whatever else has set one.
  def with_fresh_config
    previous = Compressor.config

    Compressor.instance_variable_set(:@config, nil)

    yield
  ensure
    Compressor.instance_variable_set(:@config, previous)
    Compressor.client = nil
  end

  def test_an_api_key_is_required
    with_fresh_config { check_api_key_is_required }
  end

  def check_api_key_is_required
    key = ENV.delete("COMPRESSOR_API_KEY")

    error = assert_raises(Compressor::ConfigurationError) { Compressor::Client.new }

    assert_match(/No API key/, error.message)

    ENV["COMPRESSOR_API_KEY"] = "from_env"
    Compressor::Client.new
  ensure
    key ? ENV["COMPRESSOR_API_KEY"] = key : ENV.delete("COMPRESSOR_API_KEY")
  end

  def test_settings_are_checked
    assert_raises(ArgumentError) { client(timeout: 0) }
    assert_raises(ArgumentError) { client(max_retries: -1) }
    assert_raises(ArgumentError) { client(max_retries: 1.5) }
    refute_includes client.inspect, "test_key"
  end

  def test_a_file_is_uploaded_with_its_options
    api.reply(200, api.completed.except("status"))

    job = client.upload(png.path, image: { compression: "ultra", output: { format: "webp" } })
    request = api.requests.first

    assert_equal "POST", request.method
    assert_equal "/v1/upload", request.path
    assert_equal "Bearer test_key", request.headers["authorization"]
    assert_match(%r{\Acompressor-ruby/\d}, request.headers["user-agent"])
    assert_match(/\A\h{8}-\h{4}-4\h{3}-\h{4}-\h{12}\z/, request.headers["idempotency-key"])
    assert_match(%r{\Amultipart/form-data; boundary=}, request.headers["content-type"])
    # The options are a plain field that comes first, the file a part with its name.
    assert_match(/name="data"\r\n\r\n\{"image":\{"compression":"ultra","output":\{"format":"webp"\}\}\}\r\n.*name="file"/m, request.body)
    assert_match(%r{name="file"; filename="#{Regexp.escape(File.basename(png.path))}"\r\nContent-Type: application/octet-stream\r\n\r\nPNGDATA\r\n}, request.body)

    assert_predicate job, :completed?
    assert_equal "job_1", job.id
    assert_equal "photo.webp", job.output.name
    assert_equal 250, job.output.size
    assert_equal 750, job.saved_bytes
    assert_in_delta 75.0, job.saved_percent
    assert_equal "job_1", job.to_h["id"]
  end

  def test_options_can_be_a_hash_with_string_keys_or_left_out
    api.reply(200, api.completed)
    api.reply(200, api.completed)

    client.upload(png.path, { "image" => { "compression" => "high" } }, filename: "other.png")
    client.upload(png.path)

    assert_match(/\{"image":\{"compression":"high"\}\}/, api.requests[0].body)
    assert_match(/filename="other\.png"/, api.requests[0].body)
    refute_match(/name="data"/, api.requests[1].body)
  end

  def test_files_can_be_paths_or_anything_with_read
    upload = Struct.new(:io, :original_filename) do
      def read(*args) = io.read(*args)
      def rewind = io.rewind
      def size = io.size
    end

    4.times { api.reply(200, api.completed) }

    client.upload(Pathname.new(png.path))
    client.upload(File.open(png.path, "rb"))
    client.upload(StringIO.new("BYTES"))
    client.upload(upload.new(StringIO.new("FROMFORM"), "avatar.jpg"))

    assert_match(/filename="#{Regexp.escape(File.basename(png.path))}".*PNGDATA/m, api.requests[0].body)
    assert_match(/filename="#{Regexp.escape(File.basename(png.path))}".*PNGDATA/m, api.requests[1].body)
    assert_match(/filename="file".*BYTES/m, api.requests[2].body)
    assert_match(/filename="avatar\.jpg".*FROMFORM/m, api.requests[3].body)
  end

  def test_bad_arguments_are_refused_before_a_request
    assert_raises(Errno::ENOENT) { client.upload("/nowhere/photo.png") }
    assert_raises(ArgumentError) { client.upload("") }
    assert_raises(ArgumentError) { client.upload(42) }
    assert_raises(ArgumentError) { client.upload(png.path, "options") }
    assert_raises(ArgumentError) { client.upload(png.path, filename: "") }
    assert_raises(ArgumentError) { client.upload(png.path, idempotency_key: "") }
    assert_raises(ArgumentError) { client.upload(png.path, timeout: -1) }
    assert_raises(ArgumentError) { client.fetch("") }
    assert_raises(ArgumentError) { client.fetch(nil) }
    assert_raises(ArgumentError) { client.jobs.get(" ") }
    assert_raises(ArgumentError) { client.jobs.wait("job", interval: 0) }
    assert_empty api.requests
  end

  def test_a_url_is_fetched
    api.reply(200, api.completed)

    job = client.fetch("https://example.com/photo.png", { image: { compression: "high" } }, headers: { "X-Token" => "1" }, idempotency_key: "my-key")
    request = api.requests.first

    assert_equal "/v1/fetch", request.path
    assert_equal "application/json", request.headers["content-type"]
    assert_equal "my-key", request.headers["idempotency-key"]
    assert_equal(
      { "image" => { "compression" => "high" }, "headers" => { "X-Token" => "1" }, "url" => "https://example.com/photo.png" },
      JSON.parse(request.body)
    )
    assert_predicate job, :completed?
  end

  def test_a_queued_job_is_polled_until_it_is_completed
    api.reply(202, { "id" => "job_2", "status" => "enqueued" })
    api.reply(200, { "id" => "job_2", "status" => "processing" })
    api.reply(200, api.completed("job_2"))

    job = client.upload(png.path)

    assert_equal ["/v1/upload", "/v1/jobs/job_2", "/v1/jobs/job_2"], api.requests.map(&:path)
    assert_equal [1.0, 1.5], @pauses
    assert_predicate job, :completed?
  end

  def test_a_synchronous_timeout_is_followed_by_polling
    api.reply(504, { "id" => "job_3", "code" => "job_timeout", "message" => "Still running" })
    api.reply(200, api.completed("job_3"))

    assert_equal "job_3", client.fetch("https://example.com/a.png").id
    assert_equal "/v1/jobs/job_3", api.requests.last.path
  end

  def test_a_job_that_fails_while_polled_is_raised
    api.reply(202, { "id" => "job_4", "status" => "enqueued" })
    api.reply(200, { "id" => "job_4", "status" => "failed", "error" => { "code" => "fetch_failed", "message" => "Not found" } })

    error = assert_raises(Compressor::JobFailedError) { client.upload(png.path) }

    assert_equal "fetch_failed", error.code
    assert_equal "job_4", error.job.id
    assert_predicate error.job, :failed?
    assert_match(/Not found \(fetch_failed, job job_4\)/, error.message)
  end

  def test_async_and_webhook_jobs_are_returned_as_queued
    api.reply(202, { "id" => "job_5", "status" => "enqueued" })
    api.reply(202, { "id" => "job_6", "status" => "enqueued" })

    queued = client.upload(png.path, async: true)
    hooked = client.fetch("https://example.com/a.png", webhook: { url: "https://example.com/hook" })

    assert_equal 2, api.requests.size
    assert_predicate queued, :pending?
    assert_nil queued.saved_bytes
    assert_nil queued.saved_percent
    assert_equal "enqueued", hooked.status
  end

  def test_errors_of_the_api_have_their_class_and_details
    api.reply(422, {
                "id" => "req_1", "code" => "validation_failed", "message" => "Invalid parameters",
                "errors" => [{ "field" => "image.resize.width", "message" => "must be at most 16000" }]
              })

    error = assert_raises(Compressor::ValidationError) { client.upload(png.path) }

    assert_kind_of Compressor::UnprocessableEntityError, error
    assert_equal 422, error.status
    assert_equal "validation_failed", error.code
    assert_equal "req_1", error.request_id
    assert_equal [{ "field" => "image.resize.width", "message" => "must be at most 16000" }], error.errors
    assert_equal "Invalid parameters (HTTP 422, validation_failed, request req_1)", error.message

    {
      400 => Compressor::BadRequestError, 401 => Compressor::AuthenticationError, 402 => Compressor::QuotaExceededError,
      403 => Compressor::PermissionDeniedError, 404 => Compressor::NotFoundError, 413 => Compressor::FileTooLargeError,
      415 => Compressor::UnsupportedMediaError, 422 => Compressor::UnprocessableEntityError, 418 => Compressor::APIError,
      504 => Compressor::ServerError
    }.each do |status, error_class|
      api.reply(status, { "code" => "some_code", "message" => "No" })

      assert_instance_of error_class, assert_raises(Compressor::APIError) { client(max_retries: 0).account.get }
    end
  end

  def test_an_error_that_is_not_json_keeps_its_body_and_request_id
    api.reply(502, "<html>Bad Gateway</html>", { "X-Request-Id" => "req_2" })

    error = assert_raises(Compressor::ServerError) { client(max_retries: 0).account.get }

    assert_equal "<html>Bad Gateway</html>", error.body
    assert_equal "req_2", error.request_id
    assert_nil error.code
    assert_empty error.errors
  end

  def test_failed_requests_are_retried_with_the_same_idempotency_key
    api.reply(503, { "message" => "Busy" })
    api.reply(500, { "message" => "Oops" })
    api.reply(200, api.completed)

    job = client.upload(png.path)

    assert_predicate job, :completed?
    assert_equal 3, api.requests.size
    assert_equal 1, api.requests.map { |request| request.headers["idempotency-key"] }.uniq.size
    # The file is sent whole each time.
    assert(api.requests.all? { |request| request.body.include?("PNGDATA") })
    assert_equal 2, @pauses.size
    assert_includes 0.25..0.5, @pauses[0]
    assert_includes 0.5..1.0, @pauses[1]
  end

  def test_retries_stop_at_the_limit_and_skip_errors_that_would_repeat
    3.times { api.reply(500, { "message" => "Oops" }) }

    assert_raises(Compressor::ServerError) { client.account.get }
    assert_equal 3, api.requests.size

    api.reset
    api.reply(401, { "message" => "Unknown API key" })

    assert_raises(Compressor::AuthenticationError) { client.account.get }
    assert_equal 1, api.requests.size

    api.reset
    api.reply(500, { "message" => "Oops" })

    assert_raises(Compressor::ServerError) { client.fetch("https://example.com/a.png", max_retries: 0) }
    assert_equal 1, api.requests.size
  end

  def test_retry_after_is_followed_unless_it_is_too_long
    api.reply(429, { "message" => "Slow down" }, { "Retry-After" => "3" })
    api.reply(200, api.completed)

    client.fetch("https://example.com/a.png")

    assert_equal [3.0], @pauses

    api.reply(429, { "message" => "Slow down" }, { "Retry-After" => "600" })

    error = assert_raises(Compressor::RateLimitError) { client.fetch("https://example.com/a.png") }

    assert_in_delta 600.0, error.retry_after
  end

  def test_a_stream_that_cannot_be_rewound_is_sent_once
    reader, writer = IO.pipe

    writer.write("PIPED")
    writer.close
    api.reply(503, { "message" => "Busy" })

    assert_raises(Compressor::ServerError) { client.upload(reader, filename: "pipe.bin") }
    assert_equal 1, api.requests.size
    assert_match(/PIPED/, api.requests.first.body)
  ensure
    reader&.close
  end

  def test_connection_failures_are_retried_then_raised
    client = Compressor::Client.new(api_key: "k", base_url: "http://127.0.0.1:1", sleeper: ->(seconds) { @pauses << seconds })

    error = assert_raises(Compressor::ConnectionError) { client.account.get }

    assert_match(/Could not reach the Compressor API/, error.message)
    assert_equal 2, @pauses.size
  end

  def test_a_request_that_takes_too_long_is_a_timeout
    server = TCPServer.new("127.0.0.1", 0)
    client = Compressor::Client.new(api_key: "k", base_url: "http://127.0.0.1:#{server.addr[1]}", timeout: 0.2, max_retries: 0)

    error = assert_raises(Compressor::TimeoutError) { client.account.get }

    assert_kind_of Compressor::ConnectionError, error
  ensure
    server&.close
  end

  def test_a_job_is_read_and_waited_for
    api.reply(200, { "id" => "a/b", "status" => "failed", "error" => { "code" => "processing_failed", "message" => "Damaged" } })

    job = client.jobs.get("a/b")

    assert_equal "/v1/jobs/a%2Fb", api.requests.first.path
    assert_predicate job, :failed?
    assert_equal "Damaged", job.error.message

    3.times { api.reply(200, { "id" => "job_7", "status" => "processing" }) }
    api.reply(200, api.completed("job_7"))

    assert_predicate client.jobs.wait("job_7", interval: 2), :completed?
    assert_equal [2, 2, 2, 2], @pauses
  end

  def test_waiting_gives_up_after_the_timeout
    error = assert_raises(Compressor::WaitTimeoutError) { client.jobs.wait("job_8", timeout: 0) }

    assert_equal "job_8", error.job_id
    assert_equal 0, error.timeout
    assert_empty api.requests
  end

  def test_the_account_is_read
    api.reply(200, {
                "id" => "req_3", "account" => { "id" => "acc_1", "max_file_size" => nil },
                "key" => { "name" => "CI", "prefix" => "abcd1234" },
                "quota" => { "limit" => 1000, "used" => 400, "remaining" => 600, "resets_at" => 1_800_000_000 }
              })

    account = client.account.get

    assert_equal "/v1/account", api.requests.first.path
    assert_equal "acc_1", account.id
    assert_nil account.max_file_size
    assert_equal "CI", account.key_name
    assert_equal "abcd1234", account.key_prefix
    assert_equal 600, account.quota.remaining
    assert_equal Time.at(1_800_000_000).utc, account.quota.resets_at

    api.reply(200, { "account" => { "id" => "acc_2" }, "key" => {}, "quota" => nil })

    assert_nil client.account.get.quota
  end

  def test_the_result_is_downloaded_without_the_api_key
    api.reply(200, api.completed)

    job = client.upload(png.path)

    Dir.mktmpdir do |dir|
      path = File.join(dir, "out.webp")

      assert_equal path, job.download(path)
      assert_equal "RESULT", File.binread(path)
      assert_equal ["out.webp"], Dir.children(dir)
    end

    assert_equal "RESULT", job.content
    assert_equal Encoding::BINARY, job.content.encoding

    downloads = api.requests.select { |request| request.path.start_with?("/d/") }

    assert_equal 3, downloads.size
    assert(downloads.none? { |request| request.headers.key?("authorization") })
  end

  def test_a_download_that_fails_leaves_no_file
    job = Compressor::Job.new(api.completed("missing"))

    Dir.mktmpdir do |dir|
      assert_raises(Compressor::NotFoundError) { job.download(File.join(dir, "out.webp")) }
      assert_empty Dir.children(dir)
    end

    pending = Compressor::Job.new({ "id" => "job_9", "status" => "processing" })

    assert_match(/no file to download/, assert_raises(Compressor::Error) { pending.content }.message)
  end

  def test_the_module_has_a_shared_client
    with_fresh_config do
      Compressor.configure do |config|
        config.api_key = "shared_key"
        config.base_url = api.url
        config.max_retries = 0
      end

      api.reply(200, api.completed)

      assert_predicate Compressor.fetch("https://example.com/a.png"), :completed?
      assert_equal "Bearer shared_key", api.requests.first.headers["authorization"]
      assert_same Compressor.client, Compressor.client
      assert_equal 0, Compressor.client.max_retries
    end
  end
end

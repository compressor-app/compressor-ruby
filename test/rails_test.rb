# frozen_string_literal: true

require "rails_helper"

class RailsTest < ActiveSupport::TestCase
  include StubbedAPI
  include ActiveJob::TestHelper

  setup do
    @fake = Compressor::Testing.fake!
  end

  teardown do
    Compressor::Testing.reset!
    Compressor.config.transfer = nil
    Rails.cache.clear
  end

  def attach(record, name, content: "PNGDATA" * 10, filename: "photo.png", content_type: "image/png")
    record.public_send(name).attach(io: StringIO.new(content), filename: filename, content_type: content_type)
  end

  test "the configuration comes from the application" do
    assert_equal "test_key", Compressor.config.api_key
    assert_equal "whsec_test", Compressor.config.webhook_secret
    assert_equal :media, Compressor.config.queue
  end

  test "an attachment is compressed and replaced by the result" do
    user = User.create!(name: "Ada")

    attach(user, :avatar)

    original = user.avatar.blob
    job = user.avatar.compress(image: { compression: "ultra" })

    user.reload

    assert_predicate job, :completed?
    assert_equal 1, @fake.uploads.size
    assert_equal "photo.png", @fake.uploads.first.filename
    assert_equal "PNGDATA" * 10, @fake.uploads.first.content
    assert_equal({ "image" => { "compression" => "ultra" } }, @fake.uploads.first.options)

    refute_equal original.id, user.avatar.blob.id
    assert_equal ("PNGDATA" * 10).byteslice(0, 35), user.avatar.download
    assert_equal 35, user.avatar.byte_size
    assert_equal "photo.png", user.avatar.filename.to_s
    assert_equal "image/png", user.avatar.content_type
    assert_equal({ "job" => job.id, "saved_bytes" => 35, "original_size" => 70 }, user.avatar.metadata["compressor"])
    assert_predicate user.avatar, :compressed?

    # The original is removed in the background.
    assert_enqueued_with(job: ActiveStorage::PurgeJob, args: [original])
  end

  test "a converted file gets the extension and type of its format" do
    user = User.create!

    attach(user, :avatar)
    @fake.respond_with(content: "WEBPDATA-LONGER-THAN-THE-ORIGINAL" * 5, format: "webp")
    user.avatar.compress(image: { output: { format: "webp" } })

    user.reload

    assert_equal "photo.webp", user.avatar.filename.to_s
    assert_equal "image/webp", user.avatar.content_type
    assert_equal "WEBPDATA-LONGER-THAN-THE-ORIGINAL" * 5, user.avatar.download
  end

  test "a result that is not smaller leaves the file as it is" do
    user = User.create!

    attach(user, :avatar)

    original = user.avatar.blob

    @fake.respond_with(content: "PNGDATA" * 10)
    user.avatar.compress

    user.reload

    assert_equal original.id, user.avatar.blob.id
    assert_equal 0, user.avatar.metadata["compressor"]["saved_bytes"]
    assert_predicate user.avatar, :compressed?
    assert_no_enqueued_jobs(only: ActiveStorage::PurgeJob)
  end

  test "a file shared with another record is not removed" do
    first = User.create!
    second = User.create!

    attach(first, :avatar)
    second.avatar.attach(first.avatar.blob)
    first.avatar.compress

    assert_no_enqueued_jobs(only: ActiveStorage::PurgeJob)
    assert_equal "PNGDATA" * 10, second.reload.avatar.download
  end

  test "nothing happens without an attachment" do
    assert_nil User.create!.avatar.compress
    assert_empty @fake.uploads
  end

  test "every file of has_many_attached is compressed" do
    user = User.create!

    attach(user, :documents, filename: "a.pdf", content_type: "application/pdf")
    attach(user, :documents, filename: "b.pdf", content_type: "application/pdf")

    jobs = user.documents.compress(document: { compression: "high" })

    assert_equal 2, jobs.size
    assert_equal %w[a.pdf b.pdf], @fake.uploads.map(&:filename).sort
    assert_equal [35, 35], user.reload.documents.map(&:byte_size)
  end

  test "compress_later queues a job on the configured queue" do
    user = User.create!

    attach(user, :avatar)

    assert_enqueued_with(job: Compressor::CompressJob, queue: "media") do
      user.avatar.compress_later(image: { compression: "ultra" })
    end

    perform_enqueued_jobs(only: Compressor::CompressJob)

    assert_equal({ "image" => { "compression" => "ultra" } }, @fake.uploads.first.options)
    assert_equal 35, user.reload.avatar.byte_size
  end

  test "compress_later on has_many_attached queues one job per file" do
    user = User.create!

    attach(user, :documents, filename: "a.pdf")
    attach(user, :documents, filename: "b.pdf")

    assert_enqueued_jobs(2, only: Compressor::CompressJob) { user.documents.compress_later }
  end

  test "attachments named in compress_attached are compressed when attached" do
    post = Post.create!(title: "Hello")

    assert_enqueued_jobs(1, only: Compressor::CompressJob) { attach(post, :cover) }
    assert_no_enqueued_jobs(only: Compressor::CompressJob) { attach(post, :original) }

    @fake.respond_with(content: "WEBP", format: "webp")

    # Replacing the file does not queue another job.
    assert_no_enqueued_jobs(only: Compressor::CompressJob) do
      perform_enqueued_jobs(only: Compressor::CompressJob)
    end

    post.reload

    assert_equal "photo.webp", post.cover.filename.to_s
    assert_equal({ "image" => { "compression" => "ultra", "output" => { "format" => "webp" } } }, @fake.uploads.first.options)

    assert_enqueued_jobs(2, only: Compressor::CompressJob) do
      post.images.attach(
        [{ io: StringIO.new("A" * 20), filename: "a.png" }, { io: StringIO.new("B" * 20), filename: "b.png" }]
      )
    end
  end

  test "a file that is already compressed is not compressed again when attached elsewhere" do
    user = User.create!

    attach(user, :avatar)
    user.avatar.compress

    post = Post.create!

    assert_no_enqueued_jobs(only: Compressor::CompressJob) { post.cover.attach(user.reload.avatar.blob) }
  end

  test "options that keep the result away are refused" do
    user = User.create!

    attach(user, :avatar)

    error = assert_raises(ArgumentError) { user.avatar.compress(webhook: { url: "https://example.com" }) }

    assert_match(/cannot be compressed with `webhook`/, error.message)
    assert_raises(ArgumentError) { user.avatar.compress("async" => true) }
    assert_raises(ArgumentError) { Class.new(ActiveRecord::Base).compress_attached(:file, store: { id: "x" }) }
    assert_raises(ArgumentError) { Class.new(ActiveRecord::Base).compress_attached }
    assert_empty @fake.uploads
  end

  test "an error of the api leaves the attachment alone and is not retried" do
    user = User.create!

    attach(user, :avatar)
    @fake.fail_with(422, code: "validation_failed", message: "Invalid parameters")

    assert_raises(Compressor::ValidationError) { user.avatar.compress }
    assert_equal "PNGDATA" * 10, user.reload.avatar.download

    @fake.fail_with(402, code: "quota_exceeded", message: "Quota exceeded")
    user.avatar.compress_later

    assert_raises(Compressor::QuotaExceededError) { perform_enqueued_jobs(only: Compressor::CompressJob) }
  end

  test "a failure worth another try is retried by the job" do
    user = User.create!

    attach(user, :avatar)
    # The client itself tries three times before the job is queued again.
    3.times { @fake.fail_with(503, message: "Busy") }
    user.avatar.compress_later

    perform_enqueued_jobs(only: Compressor::CompressJob)

    assert_enqueued_jobs(1, only: Compressor::CompressJob)

    perform_enqueued_jobs(only: Compressor::CompressJob)

    assert_equal 35, user.reload.avatar.byte_size
  end

  test "a job for an attachment that is gone is dropped" do
    user = User.create!

    attach(user, :avatar)
    user.avatar.compress_later
    user.avatar.attachment.destroy!

    perform_enqueued_jobs(only: Compressor::CompressJob)

    assert_empty @fake.uploads
  end

  test "compression is instrumented" do
    user = User.create!
    events = []

    attach(user, :avatar)

    ActiveSupport::Notifications.subscribed(->(event) { events << event }, "compress.compressor") do
      user.avatar.compress
    end

    assert_equal 1, events.size
    assert_predicate events.first.payload[:job], :completed?
    assert_equal user.avatar.attachment.id, events.first.payload[:attachment].id
  end

  test "with the real transport the file is uploaded from the disk service" do
    Compressor.client = client
    api.reply(200, api.completed)

    user = User.create!

    attach(user, :avatar)
    user.avatar.compress(image: { output: { format: "webp" } })

    assert_match(/filename="photo\.png".*#{"PNGDATA" * 10}/m, api.requests.first.body)
    assert_equal "RESULT", user.reload.avatar.download
    assert_equal "photo.webp", user.avatar.filename.to_s
  end

  test "with transfer set to fetch the api is given a url of the file" do
    Compressor.config.transfer = :fetch
    ActiveStorage::Current.url_options = { host: "files.example.com", protocol: "https" }

    user = User.create!

    attach(user, :avatar)
    user.avatar.compress

    assert_empty @fake.uploads
    assert_match(%r{\Ahttps://files\.example\.com/rails/active_storage/disk/.+/photo\.png\z}, @fake.fetches.first.url)
  ensure
    ActiveStorage::Current.reset
  end
end

class WebhookEndpointTest < ActionDispatch::IntegrationTest
  include StubbedAPI

  BODY = '{"id":"job_1","status":"completed","input":{"size":100},"output":{"size":40}}'
  FAILED = '{"id":"job_2","status":"failed","error":{"code":"processing_failed","message":"Damaged"}}'

  setup do
    @events = []
    @subscriber = ActiveSupport::Notifications.subscribe(/\A(completed|failed)\.compressor\z/) { |event| @events << event }
    Rails.cache.clear
  end

  teardown do
    ActiveSupport::Notifications.unsubscribe(@subscriber)
    Compressor.config.webhook_secret = "whsec_test"
  end

  def deliver(body, signature: sign(body), delivery: nil)
    headers = { "Content-Type" => "application/json", "Compressor-Signature" => signature, "Compressor-Delivery" => delivery }

    post "/compressor/webhook", params: body, headers: headers.compact
  end

  test "a signed delivery is published" do
    deliver(BODY, delivery: "dlv_1")

    assert_response :no_content
    assert_equal ["completed.compressor"], @events.map(&:name)
    assert_equal "job_1", @events.first.payload[:job].id
    assert_equal 60, @events.first.payload[:job].saved_bytes
    assert_equal "dlv_1", @events.first.payload[:delivery]
  end

  test "a failed job has its own event" do
    deliver(FAILED)

    assert_response :no_content
    assert_equal ["failed.compressor"], @events.map(&:name)
    assert_equal "Damaged", @events.first.payload[:job].error.message
  end

  test "a repeated delivery is answered but not published again" do
    2.times { deliver(BODY, delivery: "dlv_2") }

    assert_response :no_content
    assert_equal 1, @events.size

    deliver(BODY, delivery: "dlv_3")

    assert_equal 2, @events.size
  end

  test "a delivery whose subscriber fails can be repeated" do
    calls = 0
    failing = ActiveSupport::Notifications.subscribe("completed.compressor") { raise "boom" if (calls += 1) == 1 }

    deliver(BODY, delivery: "dlv_4")
    assert_response :internal_server_error

    deliver(BODY, delivery: "dlv_4")

    assert_response :no_content
    assert_equal 2, @events.size
  ensure
    ActiveSupport::Notifications.unsubscribe(failing)
  end

  test "a delivery that cannot be verified is refused" do
    deliver(BODY, signature: nil)
    assert_response :forbidden

    deliver(BODY, signature: sign(BODY, "other"))
    assert_response :forbidden

    deliver(BODY, signature: sign(BODY, "whsec_test", Time.now.to_i - 900))
    assert_response :forbidden
    assert_match(/tolerance/, response.body)

    assert_empty @events
  end

  test "other methods and a missing secret are refused" do
    get "/compressor/webhook"
    assert_response :method_not_allowed

    Compressor.config.webhook_secret = nil
    deliver(BODY)

    assert_response :internal_server_error
    assert_empty @events
  end
end

class TestingFakeTest < Minitest::Test
  def teardown
    Compressor::Testing.reset!
  end

  def test_the_fake_completes_jobs_without_a_request
    fake = Compressor::Testing.fake!

    job = Compressor.upload(StringIO.new("0123456789"), filename: "clip.mov", video: { output: { format: "mp4" } })

    assert_predicate job, :completed?
    assert_equal "video", job.input.type
    assert_equal 5, job.saved_bytes
    assert_equal "01234", job.content
    assert_equal job.id, Compressor.jobs.get(job.id).id
    assert_equal({ "video" => { "output" => { "format" => "mp4" } } }, fake.uploads.first.options)

    fake.respond_with(content: "PDF", format: "pdf")

    fetched = Compressor.fetch("https://example.com/files/report.docx?x=1")

    assert_equal "report.pdf", fetched.output.name
    assert_equal "document", fetched.output.type
    assert_equal "PDF", fetched.content
    assert_equal "https://example.com/files/report.docx?x=1", fake.fetches.first.url

    fake.fail_with(401, code: "invalid_api_key", message: "Unknown API key")

    assert_raises(Compressor::AuthenticationError) { Compressor.fetch("https://example.com/a.png") }
    assert_raises(Compressor::NotFoundError) { Compressor.jobs.get("nope") }
    assert_equal "acct_fake", Compressor.account.get.id
  end
end

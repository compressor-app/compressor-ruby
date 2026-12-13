# Compressor Ruby SDK

[![Gem](https://img.shields.io/gem/v/compressor-app.svg)](https://rubygems.org/gems/compressor-app) [![CI](https://github.com/compressor-app/compressor-ruby/actions/workflows/ci.yml/badge.svg)](https://github.com/compressor-app/compressor-ruby/actions/workflows/ci.yml) [![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

> **Try Compressor free.** Every account starts with 200 MB of compression and full API access. No credit card needed. [Create a free account](https://app.compressor.app/signup?utm_source=github&utm_medium=readme&utm_campaign=compressor-ruby)

The official Ruby library for the [Compressor API](https://compressor.app/docs/api/getting-started).
Compress, convert and resize images, video, audio, documents and other files.

- Retries, idempotency keys and job polling built in
- No dependencies: only the Ruby standard library
- A [Rails integration](#rails) for Active Storage attachments, Active Job and webhooks, loaded only inside a Rails application
- A [fake](#testing) for your tests

[Overview and recipes](https://compressor.app/integrations/ruby) · [Documentation](https://compressor.app/docs/api/getting-started) · [SDK guide](https://compressor.app/docs/api/sdks) · [Rails guide](https://compressor.app/docs/api/integrations/rails) · [API keys](https://app.compressor.app) · [Help](https://compressor.app/help)

## Install

```sh
bundle add compressor-app
```

The gem is `compressor-app` and the module is `Compressor`. Outside Bundler, `require "compressor"`.

## Quick start

```ruby
client = Compressor::Client.new(api_key: "your-api-key") # or set COMPRESSOR_API_KEY

job = client.upload("photo.jpg", image: { compression: "high" })

puts job.output.size, job.saved_percent # 257042 56.3
job.download("photo.min.jpg")
```

To configure the key once and use the module itself:

```ruby
Compressor.configure do |config|
  config.api_key = ENV["COMPRESSOR_API_KEY"]
end

Compressor.upload("photo.jpg")
```

## Upload a file

`upload` takes a path (a `String` or `Pathname`) or anything with `read`: a `File`, a `StringIO`, a `Tempfile`, or an uploaded file of Rack or Rails.

```ruby
client.upload("clip.mov", video: { output: { format: "mp4", codec: "h264" } })

client.upload(params[:photo])                      # an upload from a form

client.upload(StringIO.new(bytes), filename: "report.pdf")
```

The file is streamed, not read into memory. The name is taken from the path or the upload; pass `filename:` for anything else, because the API uses the extension as a hint.

## Fetch a file by URL

The API downloads the file itself, which is faster for large files that are already online.

```ruby
job = client.fetch("https://example.com/photo.png", image: { output: { format: "webp" } })
```

`headers:` are sent with the request the API makes to the URL:

```ruby
client.fetch(url, headers: { "Authorization" => "Bearer …" })
```

## Options

Processing options are the ones in the [API documentation](https://compressor.app/docs/api), with the same names. Give them as keywords or as a `Hash`; symbol and string keys are the same.

```ruby
client.upload("photo.jpg",
  image: {
    compression: "ultra",
    resize: { mode: "cover", width: 800, height: 600, gravity: "top" },
    output: { format: "avif" }
  })

client.upload("photo.jpg", { "image" => { "compression" => "ultra" } })
```

`filename:`, `idempotency_key:`, `timeout:` and `max_retries:` are settings of the request, not sent as options.

## The job

`upload`, `fetch`, `jobs.get` and `jobs.wait` return a `Compressor::Job`.

```ruby
job.id             # "0f4c1d7a…"
job.status         # "enqueued", "processing", "completed" or "failed"
job.completed?     # also failed? and pending?
job.url            # where the processed file is, for 2 hours
job.input          # name, type, format, mime, size, sha1
job.output
job.saved_bytes    # 331071
job.saved_percent  # 56.3
job.error          # code and message, when failed
job.to_h           # the job as the API sent it

job.download("photo.min.jpg")  # saves the file, returns the path
job.content                    # the file as a binary String
job.stream(io)                 # writes it to a File, a Tempfile, a response…
```

The download goes to a signed storage link, so your API key is not sent with it.

## Asynchronous jobs and webhooks

Large files are processed in the background. `upload` and `fetch` wait for them, polling the job until it is done, so you get a completed job either way.

To not wait, ask for an asynchronous job and read it later:

```ruby
job = client.upload("movie.mov", async: true)
job.status # "enqueued"

job = client.jobs.get(job.id)                 # its state now
job = client.jobs.wait(job.id, timeout: 600)  # or wait for it
```

Or let the API call you when it is done:

```ruby
client.upload("movie.mov", webhook: { url: "https://example.com/compressor/webhook" })
```

Verify every delivery with the webhook signing secret of your account, shown on the [Webhooks](https://app.compressor.app/api/webhooks) page. Pass the raw request body, exactly as received:

```ruby
job = Compressor::Webhooks.verify(
  request.body.read,
  request.headers["Compressor-Signature"],
  ENV["COMPRESSOR_WEBHOOK_SECRET"]
)
```

It returns the job, or raises `Compressor::WebhookVerificationError` when the signature is wrong or older than 5 minutes (`tolerance:` changes that). In Rails, [mount the endpoint](#webhooks) instead.

## Account

```ruby
account = client.account.get

account.id               # the account of the key
account.key_name         # and key_prefix
account.max_file_size    # bytes, or nil for the default
account.quota.remaining  # bytes of input left; quota is nil when billed by usage
account.quota.resets_at  # a Time
```

## Errors

Everything the gem raises is a `Compressor::Error`.

| Error | When |
| --- | --- |
| `BadRequestError` | 400 |
| `AuthenticationError` | 401: the API key is missing or wrong |
| `QuotaExceededError` | 402: the quota of the plan is used up |
| `PermissionDeniedError` | 403 |
| `NotFoundError` | 404 |
| `ConflictError` | 409: a request with the same idempotency key is still running |
| `FileTooLargeError` | 413 |
| `UnsupportedMediaError` | 415 |
| `UnprocessableEntityError` | 422: the file could not be processed |
| `ValidationError` | 422 with the code `validation_failed`; `errors` lists the fields |
| `RateLimitError` | 429 |
| `ServerError` | 500 and above |
| `ConnectionError`, `TimeoutError` | No response: the network failed, or the request took too long |
| `JobFailedError` | A job that was waited for ended as failed; `job` and `code` say more |
| `WaitTimeoutError` | `jobs.wait` gave up; the job keeps running |
| `WebhookVerificationError` | A webhook delivery could not be verified |
| `ConfigurationError` | No API key |

The first twelve are `Compressor::APIError`s:

```ruby
begin
  client.upload("photo.jpg", image: { resize: { width: -1 } })
rescue Compressor::ValidationError => e
  e.errors      # [{ "field" => "image.resize.width", "message" => "…" }]
rescue Compressor::APIError => e
  e.status      # 402
  e.code        # "quota_exceeded": branch on this, not on the message
  e.request_id  # quote it to support
  e.retry_after # seconds, on a 409 or 429 that says so
end
```

## Retries, timeouts and idempotency

A request that fails on the network, or with a 408, 409, 429, 500, 502 or 503, is sent again up to 2 times, with a growing pause, or the pause the API asks for in `Retry-After`. Every upload and fetch carries an `Idempotency-Key`, so a retry never starts a second job. A stream that cannot be rewound, such as a pipe, is sent once.

```ruby
client = Compressor::Client.new(max_retries: 5, timeout: 120)

client.upload("photo.jpg", max_retries: 0, timeout: 30, idempotency_key: "order-1841-photo")
```

By default uploads and fetches may take 630 seconds, because the API can hold a request for 10 minutes, and other requests 30.

## Rails

Inside a Rails application the gem adds methods to Active Storage attachments, a background job and a webhook endpoint. It supports Rails 7.2 and newer and needs no setup beyond the key.

### Configuration

The API key is read from `COMPRESSOR_API_KEY`, or from the credentials:

```yaml
# bin/rails credentials:edit
compressor:
  api_key: your-api-key
  webhook_secret: your-signing-secret
```

Other settings go into the configuration of the application:

```ruby
# config/application.rb
config.compressor.queue = :media       # the queue of the background job
config.compressor.transfer = :fetch    # see below
config.compressor.timeout = 120
```

### Attachments

```ruby
user.avatar.compress(image: { compression: "ultra" })
```

The file is sent to the API and replaced by the result: same name, new content, and the old file is purged in the background. When the format changes, the extension and the content type change with it (`me.png` becomes `me.webp`). A result that is not smaller leaves the file as it is. The call returns the `Compressor::Job`.

In the background, through Active Job:

```ruby
user.avatar.compress_later(image: { compression: "ultra" })

post.images.compress_later   # has_many_attached: one job per file
```

Or declare it on the model, and every file is compressed in the background when it is attached:

```ruby
class User < ApplicationRecord
  has_one_attached :avatar
  has_many_attached :photos

  compress_attached :avatar, :photos, image: { compression: "ultra", output: { format: "webp" } }
end
```

`attachment.compressed?` tells whether a file has been through Compressor, and `attachment.metadata["compressor"]` holds the job ID and the bytes saved.

The job retries network failures, rate limits and errors of the API, with growing pauses. A refused request, or a file that cannot be processed, would fail the same way again and is raised at once, to be handled like any other failed job.

By default the file travels through your application: downloaded from the storage service and uploaded to the API. With `config.compressor.transfer = :fetch` the API gets a signed URL from the service and fetches the file itself, which saves the round trip for S3, Google Cloud Storage and Azure. It does not work with the Disk service in development, where the URL points at your own machine.

An attachment cannot be compressed with `async`, `webhook` or `store`, because the result has to come back to replace the file.

### Webhooks

Mount the endpoint, and give its address to the API as the `webhook` of a job:

```ruby
# config/routes.rb
mount Compressor::WebhookEndpoint => "/compressor/webhook"
```

```ruby
Compressor.upload("movie.mov", webhook: { url: "https://example.com/compressor/webhook" })
```

The endpoint verifies each delivery with the webhook signing secret (`COMPRESSOR_WEBHOOK_SECRET` or the credentials) and answers 403 to one it cannot verify. Jobs arrive as notifications:

```ruby
# config/initializers/compressor.rb
ActiveSupport::Notifications.subscribe("completed.compressor") do |event|
  job = event.payload[:job]

  Video.find_by(compressor_job: job.id)&.update!(url: job.url)
end

ActiveSupport::Notifications.subscribe("failed.compressor") do |event|
  Rails.logger.warn("Compressor job #{event.payload[:job].id} failed")
end
```

A delivery that is repeated is answered but not published again (this uses `Rails.cache`). When a subscriber raises, the endpoint answers 500 and the API delivers again later.

Compressing an attachment is published too, as `compress.compressor`, with the `attachment` and the `job`.

## Testing

`Compressor::Testing.fake!` replaces the shared client with one that completes every job without a request, and records what was sent:

```ruby
require "compressor/testing"

class AvatarTest < ActiveSupport::TestCase
  setup { @compressor = Compressor::Testing.fake! }
  teardown { Compressor::Testing.reset! }

  test "the avatar is compressed" do
    user.avatar.compress(image: { compression: "ultra" })

    assert_equal 1, @compressor.uploads.size
    assert_equal "me.png", @compressor.uploads.first.filename
    assert_equal({ "image" => { "compression" => "ultra" } }, @compressor.uploads.first.options)
  end
end
```

By default a job returns the first half of the file it was given, so results are smaller. To decide the result, or to make a request fail:

```ruby
@compressor.respond_with(content: webp_bytes, format: "webp")
@compressor.fail_with(402, code: "quota_exceeded", message: "Quota exceeded")
```

`@compressor.fetches` records calls of `fetch`. The fake works for code that uses `Compressor.upload`, `Compressor.fetch` and attachments; a client you build yourself with `Compressor::Client.new` is not replaced.

## Configuration

| Setting | Meaning |
| --- | --- |
| `api_key` | Your API key. Defaults to `COMPRESSOR_API_KEY`. |
| `webhook_secret` | The webhook signing secret, for the Rails endpoint. |
| `timeout` | Seconds a request may take. |
| `max_retries` | How often a failed request is sent again. 2 by default. |
| `base_url` | The address of the API. |
| `queue`, `transfer` | Rails only, see above. |

Each one can be set with `Compressor.configure`, and the first, third, fourth and fifth also per client: `Compressor::Client.new(api_key:, timeout:, max_retries:, base_url:)`.

## Requirements

Ruby 3.2 or newer. The Rails integration is tested with Rails 7.2, 8.0 and 8.1.

## Development

```sh
bundle install
bundle exec rake test                    # RAILS_VERSION=7.2 for another Rails
bundle exec rubocop
```

## Other SDKs

[Node.js](https://github.com/compressor-app/compressor-node) · [Python](https://github.com/compressor-app/compressor-python) · [PHP](https://github.com/compressor-app/compressor-php) · [Go](https://github.com/compressor-app/compressor-go) · [Laravel](https://github.com/compressor-app/compressor-laravel) · [Command line](https://github.com/compressor-app/compressor-cli)

## Support

Questions and problems: the [Help Center](https://compressor.app/help). Quote the `request_id` of an error when you have one.

## License

[MIT](LICENSE)

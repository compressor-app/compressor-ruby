# frozen_string_literal: true

require "compressor"

module Compressor
  # Keeps tests away from the API.
  #
  #   require "compressor/testing"
  #
  #   fake = Compressor::Testing.fake!
  #   user.avatar.compress
  #   assert_equal 1, fake.uploads.size
  #
  # Call `Compressor::Testing.reset!` in the teardown.
  module Testing
    module_function

    # Replaces the shared client with one that completes every job without a
    # request, and returns the Fake that records what was sent.
    def fake!
      fake = Fake.new

      Compressor.client = Client.new(api_key: "fake", base_url: Fake::BASE_URL, transport: fake, sleeper: ->(_) {})

      fake
    end

    # Brings back the real client.
    def reset!
      Compressor.client = nil
    end

    # What was sent: the file name (uploads) or URL (fetches), the processing
    # options with string keys, and the content of an uploaded file.
    Call = Struct.new(:filename, :url, :options, :content, keyword_init: true)

    class Fake
      BASE_URL = "https://fake.compressor.test"

      MIME = {
        "jpg" => "image/jpeg", "jpeg" => "image/jpeg", "png" => "image/png", "webp" => "image/webp",
        "avif" => "image/avif", "gif" => "image/gif", "mp4" => "video/mp4", "webm" => "video/webm",
        "mov" => "video/quicktime", "mp3" => "audio/mpeg", "opus" => "audio/opus", "wav" => "audio/wav",
        "pdf" => "application/pdf"
      }.freeze

      attr_reader :uploads, :fetches

      def initialize
        @uploads = []
        @fetches = []
        @results = []
        @jobs = {}
        @contents = {}
      end

      # Sets the result of the next job: the content of the processed file
      # and, optionally, its format. By default a job returns the first half
      # of the file it was given.
      def respond_with(content: nil, format: nil)
        @results << { content: content, format: format }

        self
      end

      # Makes the next request fail with an error of the API.
      def fail_with(status, code: "error", message: "The request failed")
        @results << { status: status, code: code, message: message }

        self
      end

      # @api private
      def call(method, url, headers:, timeout:, json: nil, upload: nil) # rubocop:disable Lint/UnusedMethodArgument
        path = URI(url).path

        if method == "GET"
          return answer(200, account) if path == "/v1/account"

          job = @jobs[path.delete_prefix("/v1/jobs/")]

          return job ? answer(200, job) : answer(404, { "code" => "not_found", "message" => "Job not found" })
        end

        result = @results.shift || {}

        return answer(result[:status], { "code" => result[:code], "message" => result[:message] }) if result[:status]

        answer(200, upload ? uploaded(upload, result) : fetched(JSON.parse(json), result))
      end

      # @api private
      def download(url, io)
        io.write(@contents.fetch(url, ""))

        nil
      end

      private

      def uploaded(upload, result)
        content = upload[:io].read.to_s.b
        options = upload[:data] ? JSON.parse(upload[:data]) : {}

        @uploads << Call.new(filename: upload[:filename], options: options, content: content)

        complete(upload[:filename], content, result)
      end

      def fetched(body, result)
        url = body.delete("url")

        @fetches << Call.new(url: url, options: body)

        complete(File.basename(URI(url).path), "", result)
      end

      def complete(name, content, result)
        id = "job_fake_#{@jobs.size + 1}"
        format = File.extname(name).delete(".").downcase
        output_format = result[:format] || format
        output = result[:content] || content.byteslice(0, content.bytesize / 2)
        output_name = output_format == format ? name : "#{File.basename(name, ".*")}.#{output_format}"
        url = "#{BASE_URL}/d/#{id}/#{output_name}"

        @contents[url] = output

        @jobs[id] = {
          "id" => id, "status" => "completed", "url" => url,
          "input" => file(name, format, content.bytesize),
          "output" => file(output_name, output_format, output.bytesize)
        }
      end

      def file(name, format, size)
        mime = MIME.fetch(format, "application/octet-stream")
        type = { "application/pdf" => "document" }.fetch(mime) { mime.split("/").first }

        { "name" => name, "type" => type, "format" => format == "jpg" ? "jpeg" : format, "mime" => mime, "size" => size }
      end

      def account
        {
          "account" => { "id" => "acct_fake", "max_file_size" => nil },
          "key" => { "name" => "Fake", "prefix" => "fake0000" },
          "quota" => { "limit" => 1_000_000_000, "used" => 0, "remaining" => 1_000_000_000, "resets_at" => nil }
        }
      end

      def answer(status, body)
        Transport::Response.new(status, {}, JSON.generate(body))
      end
    end
  end
end

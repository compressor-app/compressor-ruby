# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)

require "minitest/autorun"
require "tempfile"
require "tmpdir"
require "webrick"

# A stand-in for the API: answers from a queue of replies and records requests.
class StubAPI
  Request = Struct.new(:method, :path, :headers, :body)

  attr_reader :url, :requests

  def initialize
    @requests = []
    @replies = []
    @server = WEBrick::HTTPServer.new(Port: 0, BindAddress: "127.0.0.1", Logger: WEBrick::Log.new(File::NULL), AccessLog: [])
    @url = "http://127.0.0.1:#{@server.config[:Port]}"

    @server.mount_proc("/") { |request, response| handle(request, response) }

    @thread = Thread.new { @server.start }
  end

  def reply(status, body, headers = {})
    @replies << [status, body, headers]
  end

  def reset
    @requests.clear
    @replies.clear
  end

  def stop
    @server.shutdown
    @thread.join
  end

  def completed(id = "job_1")
    {
      "id" => id, "status" => "completed", "url" => "#{url}/d/#{id}/photo.webp",
      "input" => { "name" => "photo.png", "type" => "image", "format" => "png", "mime" => "image/png", "size" => 1000, "sha1" => "a" * 40 },
      "output" => { "name" => "photo.webp", "type" => "image", "format" => "webp", "mime" => "image/webp", "size" => 250, "sha1" => "b" * 40 }
    }
  end

  private

  def handle(request, response)
    headers = request.header.transform_values(&:first)

    @requests << Request.new(request.request_method, request.unparsed_uri, headers, request.body.to_s)

    if request.path.start_with?("/d/")
      response.status = request.path.include?("missing") ? 404 : 200
      response["Content-Type"] = "image/webp"
      response.body = "RESULT"

      return
    end

    status, body, extra = @replies.shift || [500, { "message" => "no reply queued" }, {}]

    response.status = status
    response["Content-Type"] = "application/json"
    extra.each { |name, value| response[name] = value }
    response.body = body.is_a?(String) ? body : JSON.generate(body)
  end
end

module StubbedAPI
  def api
    @@api ||= StubAPI.new.tap { |stub| Minitest.after_run { stub.stop } } # rubocop:disable Style/ClassVars
  end

  def setup
    super
    api.reset
    @pauses = []
  end

  # A client of the stub that records its waits instead of sleeping.
  def client(**)
    Compressor::Client.new(api_key: "test_key", base_url: api.url, sleeper: ->(seconds) { @pauses << seconds }, **)
  end

  def sign(body, secret = "whsec_test", timestamp = Time.now.to_i)
    "t=#{timestamp},v1=#{OpenSSL::HMAC.hexdigest("SHA256", secret, "#{timestamp}.#{body}")}"
  end
end

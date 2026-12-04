# frozen_string_literal: true

module Compressor
  # Sends requests with Net::HTTP. A client takes any object with the same two
  # methods as its `transport:`, which is how Compressor::Testing works.
  #
  # @api private
  class Transport
    Response = Struct.new(:status, :headers, :body)

    OPEN_TIMEOUT = 10
    DOWNLOAD_TIMEOUT = 300

    TIMEOUTS = [Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout, Timeout::Error].freeze

    FAILURES = [
      SocketError, SystemCallError, IOError, OpenSSL::SSL::SSLError,
      Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Net::ProtocolError, Zlib::Error
    ].freeze

    # Sends one request and returns its Response, whatever the status.
    #
    # `json` is a body to send as JSON. `upload` is a multipart upload:
    # { data: <JSON String or nil>, io:, filename: }.
    def call(method, url, headers:, timeout:, json: nil, upload: nil)
      uri = URI(url)
      request = Net::HTTP.const_get(method.capitalize).new(uri, headers)

      if upload
        parts = []
        # The options go first, so the API has them before the file arrives.
        # A plain field, not a file part: the API reads the options from it.
        parts << ["data", upload[:data]] if upload[:data]
        parts << ["file", upload[:io], { filename: upload[:filename], content_type: "application/octet-stream" }]

        request.set_form(parts, "multipart/form-data")
      elsif json
        request["Content-Type"] = "application/json"
        request.body = json
      end

      response = connection(uri, timeout).request(request)

      Response.new(response.code.to_i, response.each_header.to_h, response.body.to_s)
    rescue *TIMEOUTS
      raise TimeoutError, "The request timed out after #{timeout} seconds"
    rescue *FAILURES => e
      raise ConnectionError, "Could not reach the Compressor API: #{e.message}"
    end

    # Writes the content at `url` to `io`. No API key is sent.
    def download(url, io)
      uri = URI(url)
      request = Net::HTTP::Get.new(uri, "User-Agent" => USER_AGENT)

      connection(uri, DOWNLOAD_TIMEOUT).request(request) do |response|
        status = response.code.to_i

        raise Errors.from_response(status, response.each_header.to_h, response.body) unless (200..299).cover?(status)

        response.read_body { |chunk| io.write(chunk) }
      end

      nil
    rescue *TIMEOUTS
      raise TimeoutError, "The download timed out"
    rescue *FAILURES => e
      # Without the URL, which is a signed link.
      raise ConnectionError, "Could not download the processed file: #{e.class}"
    end

    private

    def connection(uri, timeout)
      http = Net::HTTP.new(uri.host, uri.port)

      http.use_ssl = uri.scheme == "https"
      http.open_timeout = [OPEN_TIMEOUT, timeout].min
      http.read_timeout = timeout
      http.write_timeout = timeout
      # Retries are decided by the client, with an idempotency key.
      http.max_retries = 0

      http
    end
  end
end

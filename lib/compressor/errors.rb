# frozen_string_literal: true

module Compressor
  # Base class of every error raised by this gem.
  class Error < StandardError; end

  # No API key was given or found.
  class ConfigurationError < Error; end

  # The API answered with an error status.
  class APIError < Error
    # The HTTP status.
    attr_reader :status
    # The stable, machine-readable error code, such as "validation_failed".
    # Branch on it, not on the message. Nil when the body was not an error of
    # the API.
    attr_reader :code
    # Identifies the request. Quote it when contacting support.
    attr_reader :request_id
    # The response body: a Hash when it was JSON, otherwise a String.
    attr_reader :body
    # Seconds the API asked to wait, from the Retry-After header of a 409 or
    # 429. Nil without one.
    attr_reader :retry_after

    def initialize(message, status:, code: nil, request_id: nil, body: nil, retry_after: nil)
      @status = status
      @code = code
      @request_id = request_id
      @body = body
      @retry_after = retry_after

      details = ["HTTP #{status}", code, request_id && "request #{request_id}"].compact

      super("#{message} (#{details.join(", ")})")
    end

    # The invalid parameters of a validation error: [{ "field" => …, "message" => … }].
    def errors
      list = body.is_a?(Hash) ? body["errors"] : nil

      list.is_a?(Array) ? list : []
    end
  end

  # 400
  class BadRequestError < APIError; end
  # 401
  class AuthenticationError < APIError; end
  # 402
  class QuotaExceededError < APIError; end
  # 403
  class PermissionDeniedError < APIError; end
  # 404
  class NotFoundError < APIError; end
  # 409
  class ConflictError < APIError; end
  # 413
  class FileTooLargeError < APIError; end
  # 415
  class UnsupportedMediaError < APIError; end
  # 422
  class UnprocessableEntityError < APIError; end
  # 422 with the code "validation_failed". See #errors.
  class ValidationError < UnprocessableEntityError; end
  # 429
  class RateLimitError < APIError; end
  # 500 and above
  class ServerError < APIError; end

  # A request got no response: DNS, connection or another network failure.
  class ConnectionError < Error; end

  # A request ran into its timeout.
  class TimeoutError < ConnectionError; end

  # The job ended with the status "failed".
  class JobFailedError < Error
    attr_reader :job
    # The error code of the job, such as "processing_failed".
    attr_reader :code

    def initialize(job)
      @job = job
      @code = job.error&.code || "processing_failed"

      super("#{job.error&.message || "Job #{job.id} failed"} (#{@code}, job #{job.id})")
    end
  end

  # `jobs.wait` gave up before the job finished. The job keeps running and can
  # be waited for again.
  class WaitTimeoutError < Error
    attr_reader :job_id, :timeout

    def initialize(job_id, timeout)
      @job_id = job_id
      @timeout = timeout

      super("Job #{job_id} did not finish within #{timeout} seconds")
    end
  end

  # A webhook delivery could not be verified.
  class WebhookVerificationError < Error; end

  # @api private
  module Errors
    BY_STATUS = {
      400 => BadRequestError,
      401 => AuthenticationError,
      402 => QuotaExceededError,
      403 => PermissionDeniedError,
      404 => NotFoundError,
      409 => ConflictError,
      413 => FileTooLargeError,
      415 => UnsupportedMediaError,
      422 => UnprocessableEntityError,
      429 => RateLimitError
    }.freeze

    module_function

    # Builds the error for an error answer of the API.
    def from_response(status, headers, raw)
      body = parse(raw)
      fields = body.is_a?(Hash) ? body : {}
      code = fields["code"].is_a?(String) ? fields["code"] : nil
      message = fields["message"].is_a?(String) && !fields["message"].empty? ? fields["message"] : "HTTP #{status}"
      request_id = fields["id"].is_a?(String) && !fields["id"].empty? ? fields["id"] : headers["x-request-id"]

      error_class =
        if status == 422 && code == "validation_failed"
          ValidationError
        elsif status >= 500
          ServerError
        else
          BY_STATUS.fetch(status, APIError)
        end

      error_class.new(
        message,
        status: status,
        code: code,
        request_id: request_id,
        body: body,
        retry_after: [409, 429].include?(status) ? retry_after(headers["retry-after"]) : nil
      )
    end

    def parse(raw)
      JSON.parse(raw.to_s)
    rescue JSON::ParserError
      raw.to_s
    end

    # Reads a Retry-After header: seconds, or an HTTP date.
    def retry_after(value)
      value = value.to_s.strip

      return nil if value.empty?
      return [value.to_f, 0.0].max if value.match?(/\A\d+(\.\d+)?\z/)

      [Time.httpdate(value) - Time.now, 0.0].max
    rescue ArgumentError
      nil
    end
  end
end

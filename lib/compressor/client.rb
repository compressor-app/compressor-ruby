# frozen_string_literal: true

module Compressor
  # The client of the Compressor API.
  #
  #   client = Compressor::Client.new(api_key: "…")
  #   job = client.upload("photo.png", image: { compression: "ultra" })
  #   job.download("photo.min.png")
  class Client
    DEFAULT_BASE_URL = "https://api.compressor.app"
    # For upload and fetch: the API can hold a synchronous request for 10 minutes.
    DEFAULT_PROCESSING_TIMEOUT = 630
    DEFAULT_TIMEOUT = 30
    DEFAULT_MAX_RETRIES = 2
    DEFAULT_WAIT_TIMEOUT = 900

    RETRY_STATUSES = [408, 409, 429, 500, 502, 503].freeze
    RETRY_BASE_DELAY = 0.5
    RETRY_MAX_DELAY = 8.0
    RETRY_AFTER_LIMIT = 60.0

    POLL_FIRST_DELAY = 1.0
    POLL_MAX_DELAY = 5.0
    POLL_BACKOFF = 1.5

    attr_reader :base_url, :max_retries
    # Reads the status and result of jobs: `jobs.get(id)`, `jobs.wait(id)`.
    attr_reader :jobs
    # Checks an API key and the quota of its account: `account.get`.
    attr_reader :account

    # `api_key` defaults to `Compressor.config.api_key`, then to the
    # COMPRESSOR_API_KEY environment variable. `timeout` is in seconds and
    # applies to every request; by default uploads and fetches may take 630
    # seconds and other requests 30. `max_retries` is how often a failed
    # request is sent again.
    def initialize(api_key: nil, base_url: nil, timeout: nil, max_retries: nil, transport: nil, sleeper: nil)
      config = Compressor.config

      @api_key = api_key || config.api_key || ENV.fetch("COMPRESSOR_API_KEY", nil)

      if @api_key.to_s.empty?
        raise ConfigurationError,
              "No API key. Pass api_key: …, set Compressor.config.api_key or the COMPRESSOR_API_KEY environment variable."
      end

      timeout ||= config.timeout

      @base_url = (base_url || config.base_url || DEFAULT_BASE_URL).to_s.chomp("/")
      @max_retries = check_retries(max_retries || config.max_retries || DEFAULT_MAX_RETRIES)
      @processing_timeout = check_timeout(timeout || DEFAULT_PROCESSING_TIMEOUT)
      @timeout = check_timeout(timeout || DEFAULT_TIMEOUT)
      @transport = transport || Transport.new
      @sleeper = sleeper || ->(seconds) { sleep(seconds) }
      @jobs = Jobs.new(self)
      @account = AccountResource.new(self)
    end

    # Uploads a file and returns the completed Job, waiting for it when the
    # API handles the file asynchronously.
    #
    # `file` is a path (String or Pathname) or an object with `read`: a File,
    # a StringIO, a Tempfile or an uploaded file of Rack or Rails. Processing
    # options are given as a Hash, or as keywords:
    #
    #   client.upload("clip.mov", video: { output: { format: "mp4" } })
    #
    # With `async: true` or a `webhook:` the job is returned as it was queued.
    # Raises an APIError when the API refuses the request, and a
    # JobFailedError when a job it waited for fails.
    def upload(file, options = nil, filename: nil, idempotency_key: nil, timeout: nil, max_retries: nil, **more)
      options = check_options(options, more)
      source = UploadSource.new(file, filename)

      submit(
        options,
        path: "/v1/upload",
        upload: source,
        data: options.empty? ? nil : JSON.generate(options),
        idempotency_key: check_idempotency_key(idempotency_key),
        timeout: check_timeout(timeout || @processing_timeout),
        max_retries: source.replayable? ? check_retries(max_retries || @max_retries) : 0
      )
    end

    # Has the API fetch a file from a public URL, and returns the completed
    # Job. Takes the same options as #upload, and `headers:` for the request
    # the API makes to the URL.
    def fetch(url, options = nil, idempotency_key: nil, timeout: nil, max_retries: nil, **more)
      raise ArgumentError, "url must be a String, not #{url.class}" unless url.is_a?(String)
      raise ArgumentError, "url must not be empty" if url.strip.empty?

      options = check_options(options, more)

      submit(
        options,
        path: "/v1/fetch",
        json: JSON.generate(options.merge("url" => url)),
        idempotency_key: check_idempotency_key(idempotency_key),
        timeout: check_timeout(timeout || @processing_timeout),
        max_retries: check_retries(max_retries || @max_retries)
      )
    end

    def inspect
      "#<#{self.class.name} base_url=#{base_url.inspect}>"
    end

    # @api private
    def get(path)
      execute(method: "GET", path: path, timeout: @timeout, max_retries: @max_retries)
    end

    # @api private
    def job(data)
      Job.new(data, @transport)
    end

    # @api private
    def pause(seconds)
      @sleeper.call(seconds)
    end

    # @api private
    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    private

    # Runs an upload or a fetch, waiting for the job unless the caller asked not to.
    def submit(options, **request)
      detached = options["async"] == true || !options["webhook"].nil?

      begin
        data = execute(method: "POST", **request)
      rescue APIError => e
        # The synchronous wait ran out but the job goes on: its ID is the ID
        # of the error.
        raise unless !detached && e.status == 504 && e.code == "job_timeout" && e.request_id

        return jobs.wait(e.request_id)
      end

      result = job(data)

      return result if detached || result.completed? || result.failed?

      # The API made the job asynchronous by itself (a large file).
      jobs.wait(result.id)
    end

    # Sends one call, retrying as the retry policy allows.
    def execute(method:, path:, timeout:, max_retries:, json: nil, upload: nil, data: nil, idempotency_key: nil)
      headers = {
        "Authorization" => "Bearer #{@api_key}",
        "Accept" => "application/json",
        "User-Agent" => USER_AGENT
      }

      # One key per call, sent again on every retry of it.
      headers["Idempotency-Key"] = idempotency_key if idempotency_key

      attempt = 0

      loop do
        begin
          body = upload && { data: data, io: upload.open(attempt), filename: upload.filename }
          response = @transport.call(method, "#{@base_url}#{path}", headers: headers, timeout: timeout, json: json, upload: body)

          return decode(response) if (200..299).cover?(response.status)

          error = Errors.from_response(response.status, response.headers, response.body)
        rescue ConnectionError => e
          error = e
        ensure
          upload&.release
        end

        delay = retry_delay(error, attempt, max_retries)

        raise error unless delay

        pause(delay)
        attempt += 1
      end
    end

    # Seconds to wait before retrying after `error`, or nil to give up.
    def retry_delay(error, attempt, max_retries)
      return nil if attempt >= max_retries

      if error.is_a?(APIError)
        return nil unless RETRY_STATUSES.include?(error.status)

        # 409 and 429 say how long to wait in Retry-After.
        return error.retry_after > RETRY_AFTER_LIMIT ? nil : error.retry_after if error.retry_after
      end

      delay = [RETRY_MAX_DELAY, RETRY_BASE_DELAY * (2**attempt)].min

      # Jitter: between half of the delay and all of it.
      delay * (0.5 + (rand / 2))
    end

    def decode(response)
      data = Errors.parse(response.body)

      return data if data.is_a?(Hash)

      raise APIError.new(
        "The Compressor API answered with a body that is not a JSON object",
        status: response.status,
        request_id: response.headers["x-request-id"],
        body: response.body
      )
    end

    def check_options(options, more)
      raise ArgumentError, "options must be a Hash, not #{options.class}" unless options.nil? || options.is_a?(Hash)

      # Through JSON, so that symbol and string keys are the same thing.
      JSON.parse(JSON.generate((options || {}).merge(more)))
    end

    def check_idempotency_key(key)
      return SecureRandom.uuid if key.nil?

      unless key.is_a?(String) && (1..255).cover?(key.length) && !key.strip.empty?
        raise ArgumentError, "idempotency_key must be a String of 1 to 255 characters"
      end

      key
    end

    def check_timeout(timeout)
      raise ArgumentError, "timeout must be a number greater than 0" unless timeout.is_a?(Numeric) && timeout.positive?

      timeout
    end

    def check_retries(max_retries)
      raise ArgumentError, "max_retries must be an Integer of 0 or more" unless max_retries.is_a?(Integer) && max_retries >= 0

      max_retries
    end

    # `client.jobs`
    class Jobs
      # @api private
      def initialize(client)
        @client = client
      end

      # Returns a job in its current state. A failed job is returned, not
      # raised: check `failed?`.
      def get(id)
        @client.job(@client.get(path(id)))
      end

      # Polls a job until it is finished and returns it completed. Raises a
      # JobFailedError when it fails, and a WaitTimeoutError when it is still
      # running after `timeout` seconds (15 minutes by default). The first
      # poll is after 1 second and later ones back off to 5; with `interval`
      # every wait is that long.
      def wait(id, interval: nil, timeout: DEFAULT_WAIT_TIMEOUT)
        raise ArgumentError, "interval must be greater than 0" if interval && !interval.positive?
        raise ArgumentError, "timeout must be 0 or more" if timeout.negative?

        path = path(id)
        deadline = @client.now + timeout
        delay = POLL_FIRST_DELAY

        loop do
          remaining = deadline - @client.now

          raise WaitTimeoutError.new(id, timeout) if remaining <= 0

          @client.pause([interval || delay, remaining].min)

          job = @client.job(@client.get(path))

          return job if job.completed?
          raise JobFailedError, job if job.failed?

          delay = [POLL_MAX_DELAY, delay * POLL_BACKOFF].min
        end
      end

      private

      def path(id)
        raise ArgumentError, "job id must be a String, not #{id.class}" unless id.is_a?(String)
        raise ArgumentError, "job id must not be empty" if id.strip.empty?

        "/v1/jobs/#{URI.encode_www_form_component(id).gsub("+", "%20")}"
      end
    end

    # `client.account`
    class AccountResource
      # @api private
      def initialize(client)
        @client = client
      end

      # Returns the Account of the API key, with what is left of the quota.
      def get
        Account.new(@client.get("/v1/account"))
      end
    end
  end
end

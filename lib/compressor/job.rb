# frozen_string_literal: true

module Compressor
  # A file, before or after processing.
  #
  # `type` is the kind of file, detected from its content: "image", "video",
  # "audio", "document", "webfile", "archive", "app" or "ebook". `format` is
  # the detected format in lower case, such as "jpeg". `size` is in bytes.
  FileInfo = Data.define(:name, :type, :format, :mime, :size, :sha1) do
    # @api private
    def self.from(data)
      return nil unless data.is_a?(Hash)

      new(**members.to_h { |member| [member, data[member.to_s]] })
    end
  end

  # Why a job failed.
  JobError = Data.define(:code, :message)

  # A processing job: the result of `upload`, `fetch`, `jobs.get` and
  # `jobs.wait`, and the payload of a webhook.
  class Job
    # "enqueued", "processing", "completed" or "failed".
    attr_reader :status
    attr_reader :id
    # Where the processed file can be downloaded. Nil until the job is
    # completed. Unless a storage connector is used, it works for 2 hours.
    attr_reader :url
    # The file before and after, as FileInfo. Nil until the job is completed.
    attr_reader :input, :output
    # A JobError when the status is "failed".
    attr_reader :error

    # @api private
    def initialize(data, transport = nil)
      @data = data
      @transport = transport
      @id = data["id"]
      # A synchronous result has no status: it is a finished job.
      @status = data["status"] || "completed"
      @url = data["url"]
      @input = FileInfo.from(data["input"])
      @output = FileInfo.from(data["output"])

      failure = data["error"]

      @error = JobError.new(code: failure["code"], message: failure["message"]) if failure.is_a?(Hash)
    end

    def completed? = status == "completed"
    def failed? = status == "failed"
    # Whether the job is still enqueued or being processed.
    def pending? = !completed? && !failed?

    # The input size minus the output size, in bytes. Nil until completed.
    def saved_bytes
      return nil unless completed? && input&.size && output&.size

      input.size - output.size
    end

    # The share of the input size that was saved, in percent with one decimal.
    # Nil until completed.
    def saved_percent
      bytes = saved_bytes

      return nil if bytes.nil? || !input.size.positive?

      (bytes * 100.0 / input.size).round(1)
    end

    # Saves the processed file to `path` and returns the path. The file
    # appears under that name only once it is complete.
    def download(path)
      path = path.to_s

      raise ArgumentError, "path must not be empty" if path.empty?

      partial = "#{path}.#{SecureRandom.hex(4)}.part"

      begin
        File.open(partial, "wb") { |file| stream(file) }
        File.rename(partial, path)
      ensure
        FileUtils.rm_f(partial)
      end

      path
    end

    # The processed file as a binary String.
    def content
      buffer = StringIO.new(String.new(encoding: Encoding::BINARY))

      stream(buffer)

      buffer.string
    end

    # Writes the processed file to anything with `write`, such as a File or a
    # Tempfile, without holding it in memory.
    def stream(io)
      raise Error, "Job #{id} has no file to download: its status is \"#{status}\"" unless completed? && url

      # The URL is a signed storage link, so the API key is not sent.
      (@transport || Transport.new).download(url, io)

      io
    end

    # The job as the API sent it.
    def to_h = @data.dup

    def inspect
      "#<#{self.class.name} id=#{id.inspect} status=#{status.inspect}>"
    end
  end

  # This month's quota of an account, in bytes of input. `resets_at` is a Time,
  # or nil when the quota has no fixed date.
  Quota = Data.define(:limit, :used, :remaining, :resets_at)

  # The account and key a request was authenticated with.
  class Account
    # The ID of the account.
    attr_reader :id
    # The largest file the plan accepts, in bytes. Nil for the default of the API.
    attr_reader :max_file_size
    # The name of the API key, and its first 8 characters.
    attr_reader :key_name, :key_prefix
    # A Quota. Nil for accounts billed by usage.
    attr_reader :quota

    # @api private
    def initialize(data)
      @data = data

      account = data["account"] || {}
      key = data["key"] || {}
      quota = data["quota"]

      @id = account["id"]
      @max_file_size = account["max_file_size"]
      @key_name = key["name"]
      @key_prefix = key["prefix"]

      return unless quota.is_a?(Hash)

      @quota = Quota.new(
        limit: quota["limit"],
        used: quota["used"],
        remaining: quota["remaining"],
        resets_at: quota["resets_at"] && Time.at(quota["resets_at"]).utc
      )
    end

    # The account as the API sent it.
    def to_h = @data.dup
  end
end

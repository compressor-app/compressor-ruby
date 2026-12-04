# frozen_string_literal: true

require "test_helper"

ENV["RAILS_ENV"] = "test"
# A file, because every connection to an in-memory database gets its own.
APP_ROOT = Dir.mktmpdir("compressor-rails")
ENV["DATABASE_URL"] = "sqlite3:#{File.join(APP_ROOT, "test.sqlite3")}"

require "rails"
require "active_record/railtie"
require "active_storage/engine"
require "active_job/railtie"
require "action_controller/railtie"
require "compressor/rails"
require "compressor/testing"

# The smallest Rails application that has Active Storage.
class TestApp < Rails::Application
  config.root = APP_ROOT
  config.load_defaults Rails::VERSION::STRING.to_f
  config.eager_load = false
  config.secret_key_base = "test"
  config.logger = Logger.new(nil)
  config.cache_store = :memory_store
  config.active_job.queue_adapter = :test
  config.active_storage.service = :test
  config.active_storage.service_configurations = {
    "test" => { "service" => "Disk", "root" => File.join(config.root, "storage") }
  }

  config.compressor.api_key = "test_key"
  config.compressor.webhook_secret = "whsec_test"
  config.compressor.queue = :media
end

TestApp.routes.append do
  mount Compressor::WebhookEndpoint => "/compressor/webhook"
end

TestApp.initialize!

ActiveRecord::Migration.suppress_messages do
  Dir[ActiveStorage::Engine.root.join("db/migrate/*.rb")].each { |file| require file }

  CreateActiveStorageTables.new.migrate(:up)

  ActiveRecord::Schema.define do
    create_table(:users) { |table| table.string :name }
    create_table(:posts) { |table| table.string :title }
  end
end

class User < ActiveRecord::Base
  has_one_attached :avatar
  has_many_attached :documents
end

class Post < ActiveRecord::Base
  has_one_attached :cover
  has_many_attached :images
  has_one_attached :original

  compress_attached :cover, :images, image: { compression: "ultra", output: { format: "webp" } }
end

Minitest.after_run { FileUtils.rm_rf(APP_ROOT) }

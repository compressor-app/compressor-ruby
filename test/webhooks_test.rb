# frozen_string_literal: true

require "test_helper"
require "compressor"

class WebhooksTest < Minitest::Test
  include StubbedAPI

  BODY = '{"id":"job_1","status":"completed","input":{"size":100},"output":{"size":40}}'

  def test_a_genuine_delivery_returns_its_job
    job = Compressor::Webhooks.verify(BODY, sign(BODY), "whsec_test")

    assert_equal "job_1", job.id
    assert_equal 60, job.saved_bytes
  end

  def test_a_second_signature_is_accepted_while_a_secret_is_rotated
    timestamp, current = sign(BODY).split(",")

    assert Compressor::Webhooks.verify(BODY, "#{timestamp},v1=#{"0" * 64},#{current}", "whsec_test")
  end

  def test_a_missing_or_malformed_header_is_refused
    [nil, "", "v1=abc", "t=1,v1=zz", "nonsense"].each do |header|
      assert_raises(Compressor::WebhookVerificationError) { Compressor::Webhooks.verify(BODY, header, "whsec_test") }
    end
  end

  def test_another_secret_or_a_changed_body_is_refused
    assert_raises(Compressor::WebhookVerificationError) { Compressor::Webhooks.verify(BODY, sign(BODY, "other"), "whsec_test") }
    assert_raises(Compressor::WebhookVerificationError) { Compressor::Webhooks.verify("#{BODY} ", sign(BODY), "whsec_test") }
  end

  def test_an_old_delivery_is_refused_unless_the_tolerance_allows_it
    old = sign(BODY, "whsec_test", Time.now.to_i - 400)

    error = assert_raises(Compressor::WebhookVerificationError) { Compressor::Webhooks.verify(BODY, old, "whsec_test") }

    assert_match(/tolerance of 300 seconds/, error.message)
    assert Compressor::Webhooks.verify(BODY, old, "whsec_test", tolerance: 600)
  end

  def test_a_payload_that_is_not_a_job_is_refused
    ["not json", "[1]", '{"status":"completed"}'].each do |body|
      assert_raises(Compressor::WebhookVerificationError) { Compressor::Webhooks.verify(body, sign(body), "whsec_test") }
    end
  end

  def test_the_secret_and_payload_are_required
    assert_raises(ArgumentError) { Compressor::Webhooks.verify(BODY, sign(BODY), "") }
    assert_raises(ArgumentError) { Compressor::Webhooks.verify({ "id" => "job_1" }, sign(BODY), "whsec_test") }
  end
end

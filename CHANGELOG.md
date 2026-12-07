# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.0] - 2026-12-07

First release.

- `Compressor::Client` with `upload`, `fetch`, `jobs.get`, `jobs.wait` and `account.get`.
- Retries with idempotency keys, job polling, and a typed error for every error of the API.
- `Compressor::Webhooks.verify` for webhook deliveries.
- Rails: `compress`, `compress_later` and `compress_attached` for Active Storage attachments,
  `Compressor::CompressJob`, and `Compressor::WebhookEndpoint`.
- `Compressor::Testing` for tests without requests.

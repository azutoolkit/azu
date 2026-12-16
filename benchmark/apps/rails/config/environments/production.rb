# The production.rb of `rails new` (Rails 8.1), minus settings of frameworks this app does not load.
# Changed for the benchmark: the log level (warn, so no request is logged) and the fixed secret.
Rails.application.configure do
  config.enable_reloading = false
  config.eager_load = true
  config.consider_all_requests_local = false
  config.action_controller.perform_caching = true

  # Generated default: the app is told a TLS-terminating proxy is in front (HSTS header, secure cookies, no redirect).
  config.assume_ssl = true
  config.force_ssl = true

  config.log_tags = [ :request_id ]
  config.logger = ActiveSupport::TaggedLogging.logger(STDOUT)
  config.log_level = :warn # generated default: info, which writes several lines per request

  # A real app reads this from its encrypted credentials. A fixed dummy: the benchmark has no secret to keep.
  config.secret_key_base = "benchmark-only-dummy-secret-key-base-" + "0" * 64

  config.active_support.report_deprecations = false
  config.i18n.fallbacks = true
  config.active_record.dump_schema_after_migration = false
  config.active_record.attributes_for_inspect = [ :id ]
end

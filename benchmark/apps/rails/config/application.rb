require_relative "boot"

# The frameworks this app uses; what `rails new` skips with --skip-action-mailer, --skip-active-job,
# --skip-active-storage, --skip-action-cable, --skip-asset-pipeline ... is not loaded.
require "rails"
require "active_model/railtie"
require "active_record/railtie"
require "action_controller/railtie"
require "action_view/railtie"

Bundler.require(*Rails.groups)

module Bench
  class Application < Rails::Application
    config.load_defaults 8.1
  end
end

require "rails/railtie"

module Offshoot
  class Railtie < ::Rails::Railtie
    # Runs before database.yml and mongoid.yml are read, and before anything
    # can make Rails write a secret of the worktree's own, however the app
    # was started.
    config.before_configuration do
      next unless ::Rails.env.local?

      Offshoot.root = ::Rails.root
      Offshoot.export
      Offshoot.link_secret
      Offshoot.compose&.ensure_running(Offshoot.name)
    end

    # Browsers keep cookies per host, not per port, so each worktree's
    # session cookie needs a name of its own.
    initializer "offshoot.session_key", after: :setup_default_session_store, before: :build_middleware_stack do |app|
      next unless ::Rails.env.local? && Offshoot.worktree? && app.config.session_store

      options = app.config.session_options
      key = options[:key] || "_session_id"
      options[:key] = "#{key}#{Offshoot.suffix}" unless key.end_with?(Offshoot.suffix)
    end

    rake_tasks do
      load File.expand_path("tasks/worktree.rake", __dir__)
    end
  end
end

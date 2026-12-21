require "rails/railtie"

module Offshoot
  class Railtie < ::Rails::Railtie
    # Browsers keep cookies per host, not per port, so each worktree's
    # session cookie needs a name of its own. Rails names the cookie through
    # config.session_store, whether the app calls it or Rails does by
    # default. An initializer ordered around Rails' own would run them
    # before the app's initializers.
    module SessionKey
      def session_store(new_session_store = nil, **options)
        if new_session_store && new_session_store != :disabled && Offshoot.worktree?
          key = options[:key] || "_session_id"
          options[:key] = "#{key}#{Offshoot.suffix}" unless key.end_with?(Offshoot.suffix)
        end
        super
      end
    end

    # Runs before database.yml and mongoid.yml are read, and before anything
    # can make Rails write a secret of the worktree's own, however the app
    # was started.
    config.before_configuration do
      next unless ::Rails.env.local?

      Offshoot.root = ::Rails.root
      Offshoot.export
      Offshoot.link_secret
      # CI starts the services it wants itself.
      Offshoot.compose&.ensure_running(Offshoot.name) unless ENV["CI"]
      ::Rails.application.config.singleton_class.prepend(SessionKey)
    end

    rake_tasks do
      load File.expand_path("tasks/worktree.rake", __dir__)
    end
  end
end

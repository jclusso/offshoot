require 'fileutils'

require_relative 'offshoot/version'
require_relative 'offshoot/configuration'
require_relative 'offshoot/git'
require_relative 'offshoot/registry'
require_relative 'offshoot/compose'
require_relative 'offshoot/files'
require_relative 'offshoot/runner'
require_relative 'offshoot/databases'
require_relative 'offshoot/postgres'
require_relative 'offshoot/mongo'

# Gives each git worktree of a Rails app its own development data, ports and
# services, so several can run at once. In the main checkout it changes
# nothing but starting the services.
module Offshoot
  class Error < StandardError; end

  BASE_PORT = 3000
  SECRET = 'tmp/local_secret.txt'.freeze
  STORAGE = 'storage'.freeze
  # Read by database.yml, mongoid.yml and the app's own config.
  VARIABLES = %w[OFFSHOOT_NAME OFFSHOOT_SUFFIX].freeze
  ENVIRONMENTS = %w[development test].freeze
  # The Redis clients that read REDIS_URL when given no URL.
  REDIS_GEMS = %w[redis-client redis].freeze

  class << self
    def root
      @root ||= File.dirname(File.expand_path(ENV.fetch('BUNDLE_GEMFILE', 'Gemfile')))
    end

    def root=(path)
      @root = path.to_s
      @name = @main_checkout = @slot = @configuration = @configuration_loaded = nil
      remove_instance_variable(:@compose) if defined?(@compose)
    end

    # Offshoot does nothing anywhere else, whichever Gemfile group it's in.
    def local?
      ENVIRONMENTS.include?(ENV['RAILS_ENV'] || ENV['RACK_ENV'] || 'development')
    end

    def worktree?
      Git.worktree?(root)
    end

    # nil in the main checkout
    def name
      @name ||= Git.name_for(root) if worktree?
    end

    def suffix
      name ? "_#{name}" : ''
    end

    def main_checkout
      @main_checkout ||= Git.main_checkout(root)
    end

    # nil unless the app's compose file opts in.
    def compose
      return @compose if defined?(@compose)

      @compose = Compose.load(root, main_checkout)
    end

    def registry
      Registry.new(File.join(Git.common_dir(root), 'offshoot.json'))
    end

    # Also records the worktree's name, so worktree:prune can find its data.
    def slot
      return 0 unless worktree?

      @slot ||= registry.register(File.realpath(root), name, [BASE_PORT, *compose&.worktree_ports&.values])
    end

    def port
      BASE_PORT + slot
    end

    # Another app's worktree can have the same slot, and so the same port.
    # Rather than fail to start, a worktree's server takes the next free one.
    def free_port
      (port..).find { |candidate| Registry.port_free?(candidate) }
    end

    def url
      "http://localhost:#{ENV.fetch('PORT') { port }}"
    end

    # nil in the main checkout
    def worktree
      Worktree.new(name:, suffix:, slot:, port:, path: root) if worktree?
    end

    # Sets the variables the app's config reads, then runs the export hooks.
    # A PORT, service port or REDIS_URL that's already set is kept.
    def export
      load_configuration
      ENV['OFFSHOOT_NAME'] = name
      ENV['OFFSHOOT_SUFFIX'] = suffix
      ENV['PORT'] ||= port.to_s
      return unless worktree?

      # Records the worktree even when nothing below needs its slot, so its
      # data can be cleaned up later.
      slot
      compose&.worktree_ports&.each { |variable, base| ENV[variable] ||= (base + slot).to_s }
      ENV['REDIS_URL'] ||= redis_url if redis?
      configuration.export_hooks.each { |hook| hook.call(worktree) }
    end

    # Evaluates config as another checkout reads it: the named worktree, or
    # the main checkout for nil.
    def reading_as(name)
      saved = ENV.to_h.slice(*VARIABLES)
      ENV['OFFSHOOT_NAME'] = name
      ENV['OFFSHOOT_SUFFIX'] = name ? "_#{name}" : ''
      yield
    ensure
      VARIABLES.each { |variable| ENV[variable] = saved[variable] }
    end

    # The copied database is encrypted with keys derived from the secret
    # Rails keeps here when the app sets none, so every worktree shares the
    # main checkout's.
    def link_secret
      Files.link(File.join(main_checkout, SECRET), File.join(root, SECRET)) if worktree?
    end

    # Everything that has to happen before the app starts, run by the
    # offshoot command. Returns the variables it set.
    def setup
      raise Error, 'Offshoot only runs in development and test.' unless local?

      Dir.chdir(root)
      before = ENV.to_h
      ENV['PORT'] ||= free_port.to_s if worktree?
      export
      exported = ENV.to_h.reject { |variable, value| before[variable] == value }
      link_secret
      compose&.start(name)
      system(File.join(root, 'bin/rails'), 'worktree:setup', exception: true) if copy_pending? || deleted.any?
      exported
    end

    # The offshoot command: sets up, then runs a command, such as the one
    # that starts the server, with the worktree's variables. The command
    # runs outside the bundle, as it would from a shell script.
    def run(command)
      env = setup
      return if command.empty?

      puts "App URL: #{url}"
      $stdout.flush
      # Named twice so that a lone program with spaces in its path isn't
      # read as a shell command.
      command = [[command.first, command.first], *command.drop(1)]
      if defined?(Bundler) && Bundler.respond_to?(:with_unbundled_env)
        Bundler.with_unbundled_env { exec(env, *command) }
      else
        exec(env, *command)
      end
    end

    # What needs the app loaded, run by worktree:setup: cleans up after
    # deleted worktrees and copies the main checkout's data into a new one.
    def prepare
      return if @copying

      if deleted.any?
        begin
          prune
        rescue StandardError => e
          # Left alone, deleted worktrees' data piles up until a service
          # runs out of room, but it shouldn't keep this worktree from starting.
          warn "Could not clean up after deleted worktrees: #{e.message}"
        end
      end
      copy(replace: false) if copy_pending?
    end

    def copy_pending?
      worktree? && !File.exist?(copied_marker)
    end

    # Kept in the worktree's own git directory, which goes when the worktree
    # does and which nothing clears, as it might tmp/. Named per path, so a
    # moved worktree copies its data again.
    def copied_marker
      File.join(Git.gitdir(root), "offshoot_copied#{suffix}")
    end

    # Copies the main checkout's files and development databases into this
    # worktree. With replace, in place of what it has.
    def copy(replace: true)
      raise Error, 'Run this inside a worktree.' unless worktree?

      load_configuration
      @copying = true
      copying_alone do
        # Another setup may have finished the copy while this one waited.
        next if !replace && !copy_pending?

        copies = stores
        # Before anything is replaced, so a copy that is refused changes nothing.
        copies.each(&:check)
        FileUtils.rm_f(copied_marker)
        puts "Copying #{STORAGE}" if Files.copy(File.join(main_checkout, STORAGE), File.join(root, STORAGE), replace:)
        copies.each { |store| store.copy(replace:) }
        configuration.after_copy_hooks.each(&:call)
        # Marks the copy finished so an interrupted one is retried.
        FileUtils.touch(copied_marker)
      end
    ensure
      @copying = false
    end

    # The names Offshoot gave to worktrees that git no longer lists. Names
    # are recorded per clone, so another clone's worktrees are never here.
    def deleted
      return [] unless File.directory?(Git.common_dir(root))

      # Listed from this checkout: a bare repository has no main one.
      registry.names - Git.worktrees(root).map { |path| Git.name_for(path) }
    end

    # Drops the data of deleted worktrees.
    def prune
      load_configuration
      gone = deleted
      return puts('No deleted worktrees to clean up.') if gone.empty?

      stale = ->(name) { gone.include?(name) }
      stores.each { |store| store.prune(gone) }
      compose&.prune(stale)
      configuration.prune_hooks.each { |hook| hook.call(stale) }
      # Kept until everything above worked, so a failed prune can run again.
      registry.forget(gone)
    end

    def configuration
      @configuration ||= Configuration.new
    end

    def configure
      yield configuration
    end

    private

    # One copy at a time, so two setups in a new worktree can't drop each
    # other's work.
    def copying_alone(&)
      File.open("#{copied_marker}.lock", File::RDWR | File::CREAT) do |lock|
        lock.flock(File::LOCK_EX)
        yield
      end
    end

    def stores
      [Mongo, Postgres].select(&:applies?).map(&:new)
    end

    def redis?
      REDIS_GEMS.any? { |gem| Gem.loaded_specs.key?(gem) }
    end

    # The worktree's own Redis when compose runs one per worktree. Otherwise
    # a database of its own on the Redis at the clients' default address,
    # numbered by slot. Redis has databases 0 to 15 unless configured.
    def redis_url
      if (variable = compose&.worktree_redis_variable)
        "redis://localhost:#{ENV.fetch(variable)}/0"
      else
        "redis://localhost:6379/#{slot}"
      end
    end

    def load_configuration
      return if @configuration_loaded

      @configuration_loaded = true
      path = File.join(root, 'config/offshoot.rb')
      load path if File.exist?(path)
    end
  end
end

require_relative 'offshoot/railtie' if defined?(Rails::Railtie)

require 'date'
require 'json'
require 'shellwords'
require 'socket'
require 'yaml'

module Offshoot
  # Starts the services in the app's compose file, once the file opts in with
  # a top-level x-offshoot key, which Compose itself ignores:
  #
  #   x-offshoot:
  #     worktree: [redis]
  #
  # Every checkout shares the services that aren't listed. Each worktree runs
  # its own copy of the listed ones in a compose project of its own, on the
  # port each publishes as ${VARIABLE:-default}.
  class Compose
    FILES = %w[compose.yaml compose.yml docker-compose.yaml docker-compose.yml].freeze
    VARIABLE = /\A\$\{(\w+):?-(\d+)\}\z/

    def self.load(root, main_checkout)
      path = FILES.map { |file| File.join(root, file) }.find { |file| File.file?(file) }
      return unless path

      data = read(path)
      return unless data.is_a?(Hash) && data.key?('x-offshoot')

      # Named after the main checkout, so every worktree shares its services.
      project = data['name'] || File.basename(main_checkout).downcase.gsub(/[^a-z0-9_-]/, '')
      new(path, data, project, main_checkout)
    end

    # A compose file that hasn't opted in is none of Offshoot's business,
    # so one it can't read must not stop the app from booting.
    def self.read(path)
      YAML.safe_load_file(path, aliases: true, permitted_classes: [Date, Time])
    rescue Psych::Exception => e
      raise Error, "Could not read #{path}: #{e.message}" if File.read(path).match?(/^x-offshoot:/)
    end

    attr_reader :path, :project

    def initialize(path, data, project, main_checkout)
      @path = path
      @main_checkout = main_checkout
      @services = data['services'] || {}
      @options = data['x-offshoot'] || {}
      @project = project
    end

    def worktree_services
      Array(@options['worktree']).map(&:to_s)
    end

    # Variables that set the worktree services' published ports, to their defaults.
    def worktree_ports
      @worktree_ports ||= worktree_services.each_with_object({}) do |service, ports|
        raise Error, "x-offshoot lists #{service}, which #{File.basename(path)} doesn't define." unless @services.key?(service)

        variables = published(service).filter_map { |port| port.match(VARIABLE) }
        if variables.empty?
          raise Error, "Publish #{service}'s port as ${VARIABLE:-port} so each worktree can run its own."
        end

        variables.each { |match| ports[match[1]] = Integer(match[2]) }
      end
    end

    # The variable holding the port of the Redis or Valkey each worktree
    # runs, if it runs one.
    def worktree_redis_variable
      service = worktree_services.find do |name|
        @services.dig(name, 'image').to_s.match?(%r{(?:\A|/)(?:redis|valkey)(?:[:@]|\z)})
      end
      published(service).filter_map { |port| port[VARIABLE, 1] }.first if service
    end

    # The compose project of a worktree's own services.
    def worktree_project(name)
      "#{project}_#{name}"
    end

    # Starts every service this checkout uses, and warns when a running one
    # doesn't match the compose file.
    def start(name)
      if name
        shared = @services.keys - worktree_services
        # With no service named, Compose would start every one of them.
        start_project(project, shared, shared_env) if shared.any?
        start_project(worktree_project(name), worktree_services, worktree_env) if worktree_services.any?
      else
        start_project(project, [], {})
      end
    end

    # Starts only the services that aren't answering on their port, so it's
    # quick enough to run on every boot.
    def ensure_running(name)
      shared = @services.keys - (name ? worktree_services : [])
      down = shared.select { |service| stopped?(service) }
      start_project(project, down, name ? shared_env : {}) if down.any?
      return unless name

      down = worktree_services.select { |service| stopped?(service) }
      start_project(worktree_project(name), down, worktree_env) if down.any?
    end

    # The service publishing this host port, and the port it listens on
    # inside its container.
    def service_on(port)
      @services.each_key do |service|
        ports(service).each do |published, target|
          return [service, target] if resolve(published) == port
        end
      end
      nil
    end

    # The command that runs a program inside a shared service's container.
    # It ends with the service, so options such as -e go before the last element.
    def exec(service)
      [*compose(project), 'exec', '-T', service]
    end

    # Removes the compose projects of worktrees stale says are deleted.
    def prune(stale)
      projects = JSON.parse(IO.popen(['docker', 'compose', 'ls', '--all', '--format', 'json'], &:read))
      projects.each do |entry|
        name = entry['Name'][/\A#{Regexp.escape(project)}_(.+)\z/, 1]
        next unless stale.call(name)

        puts "Removing compose project #{entry['Name']}"
        system('docker', 'compose', '-p', entry['Name'], 'down', '--volumes', exception: true)
      end
    end

    private

    # The shared services are the main checkout's, whichever checkout starts
    # them, so their relative paths, such as a data folder's, resolve there.
    def compose(project)
      command = ['docker', 'compose', '-f', path, '-p', project]
      project == self.project ? command + ['--project-directory', @main_checkout] : command
    end

    # Unsets the worktree's port variables so the shared services keep their defaults.
    def shared_env
      worktree_ports.keys.to_h { |variable| [variable, nil] }
    end

    # The ports this worktree's own services publish.
    def worktree_env
      worktree_ports.keys.to_h { |variable| [variable, ENV.fetch(variable, nil)] }
    end

    def start_project(project, services, env)
      compose = compose(project)
      # Running containers may be shared, so never replace them.
      system(env, *compose, 'up', '--detach', '--wait', '--no-recreate', *services, exception: true)
      warn_if_changed(compose, services, env)
    end

    def warn_if_changed(compose, services, env)
      hashes = services.empty? ? '*' : services.join(',')
      expected = IO.popen(env, [*compose, 'config', '--hash', hashes], &:read)
      ids = IO.popen(env, [*compose, 'ps', '--quiet', *services], &:read).split
      return if ids.empty?

      format = '{{index .Config.Labels "com.docker.compose.service"}} ' \
               '{{index .Config.Labels "com.docker.compose.config-hash"}}'
      running = IO.popen(['docker', 'inspect', '--format', format, *ids], &:read)
      return if running.split("\n").sort == expected.split("\n").sort

      command = [*env.compact.map { |pair| pair.join('=') }, Shellwords.join([*compose, 'up', '--detach', '--wait', *services])]
      warn "#{File.basename(path)} differs from the running #{compose[compose.index('-p') + 1]} services. " \
           "Run `#{command.join(' ')}` to apply it."
    end

    # A service with no published port can't be checked, so it counts as running.
    def stopped?(service)
      published = ports(service).filter_map { |port, _| resolve(port) }
      published.any? && published.none? { |port| listening?(port) }
    end

    def listening?(port)
      TCPSocket.new('127.0.0.1', port, connect_timeout: 1).close
      true
    rescue SystemCallError, IO::TimeoutError
      false
    end

    # Published host ports, as written, with the ports they map to inside
    # the container.
    def ports(service)
      Array(@services.dig(service, 'ports')).filter_map do |port|
        if port.is_a?(Hash)
          [port['published']&.to_s, port['target'].to_i] if port['published']
        else
          spec = port.to_s.sub(%r{/\w+\z}, '')
          host, _, target = spec.rpartition(':')
          [host.sub(/\A(?:\[[^\]]*\]|[\d.]+):/, ''), target.to_i] unless host.empty?
        end
      end
    end

    def published(service)
      ports(service).map(&:first)
    end

    def resolve(port)
      if (match = port.match(VARIABLE))
        Integer(ENV.fetch(match[1], match[2]))
      elsif port.match?(/\A\d+\z/)
        Integer(port)
      end
    end
  end
end

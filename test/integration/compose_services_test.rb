require 'test_helper'
require 'open3'
require 'securerandom'
require 'socket'

# Boots a small Rails app whose compose file gives each worktree its own
# Redis, against the real docker command.
class ComposeServicesTest < Minitest::Test
  LIB = File.expand_path('../../lib', __dir__)
  GEMFILE = File.expand_path('../../Gemfile', __dir__)

  def test_a_worktree_runs_its_own_service_until_the_worktree_is_deleted
    with_app do |prefix, main, worktree|
      name = Offshoot::Git.name_for(worktree)

      # Booting starts the services that aren't answering.
      shared_port = boot(main)
      port = boot(worktree)

      refute_equal shared_port, port
      assert_equal '+PONG', ping(shared_port)
      assert_equal '+PONG', ping(port)
      assert_equal [prefix, "#{prefix}_#{name}"], projects(prefix)
      assert_equal ["#{prefix}_#{name}_cache", "#{prefix}_cache"].sort, volumes(prefix)

      git('-C', main, 'worktree', 'remove', '--force', worktree)
      output = rails(main, 'worktree:setup')

      assert_match "Removing compose project #{prefix}_#{name}", output
      assert_equal [prefix], projects(prefix)
      assert_equal ["#{prefix}_cache"], volumes(prefix)
      assert_equal '+PONG', ping(shared_port)
      assert_nil ping(port)
    end
  end

  private

  def with_app
    skip "Docker isn't running" unless system('docker', 'info', out: File::NULL, err: File::NULL)

    prefix = "offshoot_#{SecureRandom.hex(4)}"
    with_repository(app_files(prefix, free_port)) do |main, worktree|
      yield prefix, main, worktree
    ensure
      # Only this test's own projects, which nothing else uses.
      projects(prefix).each do |project|
        system('docker', 'compose', '-p', project, 'down', '--volumes', out: File::NULL, err: File::NULL)
      end
    end
  end

  def free_port
    server = TCPServer.new('127.0.0.1', 0)
    server.addr[1]
  ensure
    server.close
  end

  def app_files(prefix, port)
    {
      'config.ru' => '',
      'Rakefile' => "require_relative \"config/application\"\nRails.application.load_tasks\n",
      'config/application.rb' => <<~RUBY,
        require "rails"
        require "action_controller/railtie"
        require "offshoot"

        module Dummy
          class Application < Rails::Application
            config.load_defaults 8.1
            config.eager_load = false
            config.logger = Logger.new(nil)
          end
        end
      RUBY
      'config/environment.rb' => "require_relative \"application\"\nRails.application.initialize!\n",
      'compose.yaml' => <<~YAML
        name: #{prefix}
        x-offshoot:
          worktree: [cache]
        services:
          cache:
            image: redis:8
            ports: ["127.0.0.1:${CACHE_PORT:-#{port}}:6379"]
            volumes: [cache:/data]
            healthcheck:
              test: [CMD, redis-cli, ping]
              interval: 1s
              retries: 60
        volumes:
          cache:
      YAML
    }
  end

  # CI is unset so that booting the app starts the compose services.
  def environment
    { 'BUNDLE_GEMFILE' => GEMFILE, 'RAILS_ENV' => 'development', 'RUBYOPT' => "-I#{LIB}", 'CI' => nil, 'CACHE_PORT' => nil }
  end

  # Boots the app and returns the port its cache is on.
  def boot(root)
    script = %(require "bundler/setup"; require "./config/environment"; puts ENV.fetch("CACHE_PORT", #{default_port(root)}))
    output, error, status = Open3.capture3(environment, 'ruby', '-e', script, chdir: root)
    assert_predicate status, :success?, error
    Integer(output.lines.last)
  end

  def default_port(root)
    File.read(File.join(root, 'compose.yaml'))[/CACHE_PORT:-(\d+)/, 1]
  end

  def rails(root, task)
    script = "require 'bundler/setup'; require 'rake'; load 'Rakefile'; Rake::Task[#{task.inspect}].invoke"
    output, error, status = Open3.capture3(environment, 'ruby', '-e', script, chdir: root)
    assert_predicate status, :success?, error
    output
  end

  # Redis's answer to a ping, or nil when nothing is listening.
  def ping(port)
    socket = TCPSocket.new('127.0.0.1', port, connect_timeout: 2)
    socket.write("PING\r\n")
    socket.gets&.strip
  rescue SystemCallError, IO::TimeoutError
    nil
  ensure
    socket&.close
  end

  def projects(prefix)
    names = JSON.parse(IO.popen(['docker', 'compose', 'ls', '--all', '--format', 'json'], &:read))
    names.filter_map { |project| project['Name'][/\A#{prefix}.*/] }.sort
  end

  def volumes(prefix)
    IO.popen(['docker', 'volume', 'ls', '--quiet', '--filter', "name=#{prefix}"], &:read).split.sort
  end
end

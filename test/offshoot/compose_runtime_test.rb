require 'test_helper'
require 'socket'

# Runs Compose against a stand-in for the docker command, which records how
# it was called and answers from files.
class Offshoot::ComposeRuntimeTest < Minitest::Test
  DOCKER = <<~SH.freeze
    #!/bin/sh
    echo "REDIS_PORT=${REDIS_PORT-unset} $*" >> "$FAKE_DOCKER/log"
    case " $* " in
      *" config --hash "*) cat "$FAKE_DOCKER/config" 2>/dev/null ;;
      *" ps --quiet "*) cat "$FAKE_DOCKER/ps" 2>/dev/null ;;
      " inspect "*) cat "$FAKE_DOCKER/inspect" 2>/dev/null ;;
      *" ls "*) cat "$FAKE_DOCKER/ls" 2>/dev/null ;;
    esac
    exit 0
  SH

  def test_the_main_checkout_starts_every_service_in_the_shared_project
    with_docker do |compose|
      compose.start(nil)

      assert_equal ["REDIS_PORT=unset compose -f #{compose.path} -p shop --project-directory #{@dir} up --detach --wait --no-recreate"], calls('up')
    end
  end

  def test_a_worktree_starts_the_shared_services_and_its_own
    with_docker do |compose|
      with_env('REDIS_PORT' => @redis.to_s) { compose.start('feature_abc123') }

      assert_equal [
        "REDIS_PORT=unset compose -f #{compose.path} -p shop --project-directory #{@dir} up --detach --wait --no-recreate mongo search",
        "REDIS_PORT=#{@redis} compose -f #{compose.path} -p shop_feature_abc123 up --detach --wait --no-recreate redis"
      ], calls('up')
    end
  end

  def test_boot_starts_only_the_services_that_are_not_answering
    with_docker do |compose|
      listening(@mongo) do
        with_env('REDIS_PORT' => @redis.to_s) { compose.ensure_running('feature_abc123') }
      end

      assert_equal [
        "REDIS_PORT=unset compose -f #{compose.path} -p shop --project-directory #{@dir} up --detach --wait --no-recreate search",
        "REDIS_PORT=#{@redis} compose -f #{compose.path} -p shop_feature_abc123 up --detach --wait --no-recreate redis"
      ], calls('up')
    end
  end

  def test_boot_runs_nothing_when_every_service_answers
    with_docker do |compose|
      listening(@mongo, @redis, @search) do
        with_env('REDIS_PORT' => @redis.to_s) { compose.ensure_running('feature_abc123') }
      end

      assert_empty calls
    end
  end

  def test_the_main_checkout_counts_a_worktree_service_as_its_own
    with_docker do |compose|
      listening(@mongo, @search) { compose.ensure_running(nil) }

      assert_equal ["REDIS_PORT=unset compose -f #{compose.path} -p shop --project-directory #{@dir} up --detach --wait --no-recreate redis"], calls('up')
    end
  end

  def test_warns_when_a_running_service_differs_from_the_compose_file
    with_docker do |compose|
      answer('config', "mongo new\n")
      answer('ps', "container\n")
      answer('inspect', "mongo old\n")

      _, error = capture_io { compose.start(nil) }

      assert_match 'compose.yaml differs from the running shop services', error
    end
  end

  def test_says_nothing_when_the_running_services_match
    with_docker do |compose|
      answer('config', "mongo same\n")
      answer('ps', "container\n")
      answer('inspect', "mongo same\n")

      _, error = capture_io { compose.start(nil) }

      assert_empty error
    end
  end

  def test_prune_removes_only_deleted_worktrees_projects
    with_docker do |compose|
      projects = %w[shop shop_gone_abc123 shop_live_def456 other_gone_abc123]
      answer('ls', JSON.generate(projects.map { |name| { 'Name' => name } }))

      capture_io { compose.prune(->(name) { name == 'gone_abc123' }) }

      assert_equal ['REDIS_PORT=unset compose -p shop_gone_abc123 down --volumes'], calls('down')
    end
  end

  # With no service named, Compose starts every one of them.
  def test_a_worktree_with_no_shared_services_starts_only_its_own
    with_docker do |compose|
      File.write(compose.path, <<~YAML)
        name: shop
        x-offshoot:
          worktree: [redis]
        services:
          redis:
            image: redis
            ports: ["127.0.0.1:${REDIS_PORT:-#{@redis}}:6379"]
      YAML
      own = Offshoot::Compose.load(@dir, @dir)

      with_env('REDIS_PORT' => @redis.to_s) { own.start('feature_abc123') }

      assert_equal [
        "REDIS_PORT=#{@redis} compose -f #{own.path} -p shop_feature_abc123 up --detach --wait --no-recreate redis"
      ], calls('up')
    end
  end

  def test_the_warning_gives_a_command_that_keeps_the_worktrees_port
    with_docker do |compose|
      answer('config', "redis new\n")
      answer('ps', "container\n")
      answer('inspect', "redis old\n")

      _, error = capture_io do
        with_env('REDIS_PORT' => @redis.to_s) { compose.start('feature_abc123') }
      end

      assert_includes error, "`docker compose -f #{compose.path} -p shop --project-directory #{@dir} up --detach --wait mongo search`"
      assert_includes error, "`REDIS_PORT=#{@redis} docker compose -f #{compose.path} -p shop_feature_abc123 up --detach --wait redis`"
    end
  end

  # A relative path in a shared service, such as its data folder, has to
  # mean the same folder from every checkout.
  def test_a_worktree_runs_the_shared_services_from_the_main_checkout
    with_docker do |compose|
      main = File.join(@dir, 'main')
      from_worktree = Offshoot::Compose.load(@dir, main)

      with_env('REDIS_PORT' => @redis.to_s) { from_worktree.start('feature_abc123') }

      assert_equal [
        "REDIS_PORT=unset compose -f #{compose.path} -p shop --project-directory #{main} up --detach --wait --no-recreate mongo search",
        "REDIS_PORT=#{@redis} compose -f #{compose.path} -p shop_feature_abc123 up --detach --wait --no-recreate redis"
      ], calls('up')
    end
  end

  private

  def with_docker
    Dir.mktmpdir do |dir|
      @dir = File.realpath(dir)
      @mongo, @redis, @search = free_ports(3)
      File.write(File.join(@dir, 'docker'), DOCKER)
      File.chmod(0o755, File.join(@dir, 'docker'))
      File.write(File.join(@dir, 'compose.yaml'), <<~YAML)
        name: shop
        x-offshoot:
          worktree: [redis]
        services:
          mongo:
            image: mongo
            ports: ["127.0.0.1:#{@mongo}:27017"]
          redis:
            image: redis
            ports: ["127.0.0.1:${REDIS_PORT:-#{@redis}}:6379"]
          search:
            image: search
            ports: ["127.0.0.1:#{@search}:9200"]
      YAML
      with_env('PATH' => "#{@dir}:#{ENV['PATH']}", 'FAKE_DOCKER' => @dir, 'REDIS_PORT' => nil) do
        yield Offshoot::Compose.load(@dir, @dir)
      end
    end
  end

  def free_ports(count)
    servers = Array.new(count) { TCPServer.new('127.0.0.1', 0) }
    servers.map { |server| server.addr[1] }
  ensure
    servers.each(&:close)
  end

  def listening(*ports)
    servers = ports.map { |port| TCPServer.new('127.0.0.1', port) }
    yield
  ensure
    servers.each(&:close)
  end

  def answer(command, output)
    File.write(File.join(@dir, command), output)
  end

  # The docker commands run so far, with the REDIS_PORT each one saw.
  def calls(subcommand = nil)
    log = File.join(@dir, 'log')
    lines = File.exist?(log) ? File.readlines(log, chomp: true) : []
    subcommand ? lines.grep(/ #{subcommand}( |\z)/) : lines
  end
end

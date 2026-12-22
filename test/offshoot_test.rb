require 'test_helper'

class OffshootTest < Minitest::Test
  VARIABLES = %w[OFFSHOOT_NAME OFFSHOOT_SUFFIX PORT REDIS_PORT REDIS_URL SEARCH_PREFIX RAILS_ENV RACK_ENV].freeze

  def setup
    @directory = Dir.pwd
    @saved = ENV.to_h.slice(*VARIABLES)
    VARIABLES.each { |variable| ENV.delete(variable) }
  end

  def teardown
    VARIABLES.each { |variable| ENV[variable] = @saved[variable] }
    # Offshoot.setup moves into the checkout.
    Dir.chdir(@directory)
    Offshoot.root = @directory
  end

  def test_exports_nothing_worktree_specific_in_the_main_checkout
    with_repository do |main, _|
      Offshoot.root = main
      Offshoot.export

      assert_nil ENV['OFFSHOOT_NAME']
      assert_equal '', ENV['OFFSHOOT_SUFFIX']
      assert_equal '3000', ENV['PORT']
    end
  end

  def test_exports_a_worktrees_name_and_ports
    with_repository do |main, worktree|
      File.write(File.join(worktree, 'compose.yaml'), <<~YAML)
        x-offshoot:
          worktree: [redis]
        services:
          redis:
            image: redis
            ports: ["127.0.0.1:${REDIS_PORT:-46000}:6379"]
      YAML
      Offshoot.root = worktree
      Offshoot.export

      name = Offshoot::Git.name_for(worktree)
      registry = JSON.parse(File.read(File.join(main, '.git/offshoot.json')))
      slot = registry.fetch('slots').fetch(worktree)
      assert_equal [name], registry.fetch('names')
      assert_equal name, ENV['OFFSHOOT_NAME']
      assert_equal "_#{name}", ENV['OFFSHOOT_SUFFIX']
      assert_equal (3000 + slot).to_s, ENV['PORT']
      assert_equal (46_000 + slot).to_s, ENV['REDIS_PORT']
    end
  end

  def test_gives_a_worktree_its_own_redis_database
    with_repository do |_, worktree|
      Offshoot.root = worktree

      with_redis_gem { Offshoot.export }

      assert_equal "redis://localhost:6379/#{Offshoot.slot}", ENV['REDIS_URL']
    end
  end

  def test_points_redis_at_a_worktrees_own_compose_redis
    with_repository do |_, worktree|
      File.write(File.join(worktree, 'compose.yaml'), <<~YAML)
        x-offshoot:
          worktree: [cache]
        services:
          cache:
            image: valkey/valkey:8
            ports: ["127.0.0.1:${CACHE_PORT:-46100}:6379"]
      YAML
      Offshoot.root = worktree

      with_redis_gem { Offshoot.export }

      assert_equal "redis://localhost:#{46_100 + Offshoot.slot}/0", ENV['REDIS_URL']
    end
  end

  def test_leaves_redis_alone_without_a_redis_client_or_in_the_main_checkout
    with_repository do |main, worktree|
      Offshoot.root = worktree
      Offshoot.export

      assert_nil ENV['REDIS_URL']

      Offshoot.root = main
      with_redis_gem { Offshoot.export }

      assert_nil ENV['REDIS_URL']
    end
  end

  def test_keeps_a_redis_url_set_by_hand
    with_repository do |_, worktree|
      Offshoot.root = worktree
      ENV['REDIS_URL'] = 'redis://cache.internal:6379/4'

      with_redis_gem { Offshoot.export }

      assert_equal 'redis://cache.internal:6379/4', ENV['REDIS_URL']
    end
  end

  def test_runs_export_hooks_in_a_worktree
    with_repository('config/offshoot.rb' => <<~RUBY) do |main, worktree|
      Offshoot.configure do |config|
        config.export { |worktree| ENV["SEARCH_PREFIX"] = "search_\#{worktree.name}_\#{worktree.slot}" }
      end
    RUBY
      Offshoot.root = worktree
      Offshoot.export

      assert_equal "search_#{Offshoot.name}_#{Offshoot.slot}", ENV['SEARCH_PREFIX']

      ENV.delete('SEARCH_PREFIX')
      Offshoot.root = main
      Offshoot.export

      assert_nil ENV['SEARCH_PREFIX']
    end
  end

  def test_keeps_a_port_set_by_hand
    with_repository do |_, worktree|
      Offshoot.root = worktree
      ENV['PORT'] = '4321'

      Offshoot.export

      assert_equal '4321', ENV['PORT']
      # Still recorded, so its data can be cleaned up.
      assert_equal [Offshoot.name], Offshoot.registry.names
    end
  end

  def test_reads_config_as_another_checkout_does
    with_repository do |_, worktree|
      Offshoot.root = worktree
      Offshoot.export

      main = Offshoot.reading_as(nil) { ENV.values_at('OFFSHOOT_NAME', 'OFFSHOOT_SUFFIX') }
      other = Offshoot.reading_as('other_abc123') { ENV.values_at('OFFSHOOT_NAME', 'OFFSHOOT_SUFFIX') }

      assert_equal [nil, ''], main
      assert_equal %w[other_abc123 _other_abc123], other
      assert_equal "_#{Offshoot.name}", ENV['OFFSHOOT_SUFFIX']
    end
  end

  def test_links_the_main_checkouts_secret
    with_repository do |main, worktree|
      FileUtils.mkdir_p(File.join(main, 'tmp'))
      File.write(File.join(main, Offshoot::SECRET), 'secret')
      Offshoot.root = worktree

      Offshoot.link_secret

      assert_equal File.join(main, Offshoot::SECRET), File.readlink(File.join(worktree, Offshoot::SECRET))
    end
  end

  def test_links_nothing_in_the_main_checkout
    with_repository do |main, _|
      FileUtils.mkdir_p(File.join(main, 'tmp'))
      File.write(File.join(main, Offshoot::SECRET), 'secret')
      Offshoot.root = main

      refute Offshoot.link_secret
      refute File.symlink?(File.join(main, Offshoot::SECRET))
    end
  end

  def test_finds_recorded_worktrees_that_were_deleted
    with_repository do |main, worktree|
      Offshoot.root = worktree
      name = Offshoot.name
      Offshoot.export
      Offshoot.root = main

      assert_empty Offshoot.deleted

      git('-C', main, 'worktree', 'remove', '--force', worktree)

      assert_equal [name], Offshoot.deleted
    end
  end

  def test_finds_no_deleted_worktrees_outside_a_repository
    Dir.mktmpdir do |dir|
      Offshoot.root = dir

      assert_empty Offshoot.deleted
    end
  end

  def test_finds_no_deleted_worktrees_when_the_git_directory_is_kept_apart
    Dir.mktmpdir do |dir|
      checkout = File.join(File.realpath(dir), 'checkout')
      git('init', '-q', "--separate-git-dir=#{File.join(File.realpath(dir), 'store')}", checkout)
      Offshoot.root = checkout

      assert_empty Offshoot.deleted
    end
  end

  # A bare repository has no main checkout to list them from.
  def test_finds_no_deleted_worktrees_in_a_bare_repositorys_worktree
    with_repository do |main, _|
      Dir.mktmpdir do |dir|
        dir = File.realpath(dir)
        git('clone', '-q', '--bare', main, File.join(dir, 'app.git'))
        git('-C', File.join(dir, 'app.git'), 'worktree', 'add', '-q', File.join(dir, 'feature'))
        Offshoot.root = File.join(dir, 'feature')
        Offshoot.export

        assert_equal [Offshoot.name], Offshoot.registry.names
        assert_empty Offshoot.deleted
      end
    end
  end

  def test_prune_skips_work_when_no_recorded_worktree_is_gone
    with_repository do |main, worktree|
      Offshoot.root = worktree
      Offshoot.export
      Offshoot.root = main

      out, = capture_io { Offshoot.prune }

      assert_match 'No deleted worktrees', out
      assert_equal [Offshoot::Git.name_for(worktree)], Offshoot.registry.names
    end
  end

  def test_setup_returns_the_variables_it_set
    with_repository do |main, _|
      Offshoot.root = main

      exported = Offshoot.setup

      assert_equal({ 'OFFSHOOT_SUFFIX' => '', 'PORT' => '3000' }, exported)
    end
  end

  def test_setup_refuses_to_run_outside_development_and_test
    with_repository do |main, _|
      Offshoot.root = main

      %w[production staging].each do |env|
        ENV['RAILS_ENV'] = env

        assert_raises(Offshoot::Error) { Offshoot.setup }
      end
      assert_nil ENV['PORT']

      ENV['RAILS_ENV'] = 'test'

      assert_equal '3000', Offshoot.setup['PORT']
    end
  end

  # The second of two setups waits for the first, then finds the copy done.
  def test_a_setup_that_waited_for_another_copies_nothing
    with_repository do |main, worktree|
      FileUtils.mkdir_p(File.join(main, 'storage'))
      File.write(File.join(main, 'storage/upload.txt'), 'upload')
      Offshoot.root = worktree
      marker = Offshoot.copied_marker
      waiting = nil
      File.open("#{marker}.lock", File::RDWR | File::CREAT) do |lock|
        lock.flock(File::LOCK_EX)
        waiting = Thread.new { Offshoot.copy(replace: false) }
        sleep 0.05 while waiting.alive? && waiting.status != 'sleep'
        FileUtils.touch(marker)
      end
      waiting.join

      refute File.exist?(File.join(worktree, 'storage/upload.txt'))
    end
  end

  # Not in tmp/, which a developer may clear, and then the first copy would
  # run again over the worktree's data.
  def test_records_a_finished_copy_in_the_worktrees_git_directory
    with_repository do |main, worktree|
      Offshoot.root = worktree

      assert_equal File.join(main, '.git/worktrees', File.basename(worktree)), File.dirname(Offshoot.copied_marker)
    end
  end

  def test_copy_refuses_to_run_in_the_main_checkout
    with_repository do |main, _|
      Offshoot.root = main

      assert_raises(Offshoot::Error) { Offshoot.copy }
    end
  end

  private

  def with_redis_gem
    Gem.loaded_specs['redis-client'] = Gem::Specification.new('redis-client', '0.25.0')
    yield
  ensure
    Gem.loaded_specs.delete('redis-client')
  end
end

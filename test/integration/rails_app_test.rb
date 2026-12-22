require 'test_helper'
require 'open3'
require 'securerandom'

# Boots a small Rails app in the main checkout and a worktree of a real
# repository, each in a process of its own.
class RailsAppTest < Minitest::Test
  LIB = File.expand_path('../../lib', __dir__)
  GEMFILE = File.expand_path('../../Gemfile', __dir__)

  def test_a_worktree_gets_its_own_session_cookie_and_the_main_checkouts_secret
    with_repository(app_files) do |main, worktree|
      # A secret of its own, as a worktree that booted without Offshoot has.
      File.write(File.join(worktree, 'tmp/local_secret.txt'), SecureRandom.hex(64))
      main_state = boot(main)
      state = boot(worktree)
      name = Offshoot::Git.name_for(worktree)

      assert_equal '_dummy_session', main_state['session_key']
      assert_equal "_dummy_session_#{name}", state['session_key']
      assert_equal "_#{name}", state['suffix']
      assert state['linked']
      assert_equal main_state['secret'], state['secret']
    end
  end

  def test_suffixes_a_session_cookie_the_app_names_itself
    store = %(Rails.application.config.session_store :cookie_store, key: "_shop", expire_after: 2.weeks\n)
    with_repository(app_files.merge('config/initializers/session_store.rb' => store)) do |main, worktree|
      assert_equal '_shop', boot(main)['session_key']
      assert_equal "_shop_#{Offshoot::Git.name_for(worktree)}", boot(worktree)['session_key']
    end
  end

  def test_leaves_compose_services_to_ci
    compose = <<~YAML
      x-offshoot:
        worktree: []
      services:
        search:
          image: offshoot.invalid/never-pulled
          ports: ["127.0.0.1:47999:9200"]
    YAML
    with_repository(app_files.merge('compose.yaml' => compose)) do |main, _|
      assert_equal '_dummy_session', boot(main, 'CI' => 'true')['session_key']
    end
  end

  # Rails sets up autoloading after the app's initializers, which may
  # configure it.
  def test_the_apps_initializers_still_run_before_rails_finishes_booting
    with_repository(app_files) do |_, worktree|
      assert_equal 'constant', boot(worktree)['inflected']
    end
  end

  def test_db_prepare_copies_the_main_checkouts_data_into_a_new_worktree_once
    with_databases do |prefix, main, worktree|
      name = Offshoot::Git.name_for(worktree)
      copy = "#{prefix}_development_#{name}"
      marker = File.join(main, '.git/worktrees', File.basename(worktree), "offshoot_copied_#{name}")

      rails(worktree, 'db:prepare', 'RAILS_ENV' => 'test')

      refute_includes databases, copy
      refute File.exist?(marker)

      rails(worktree, 'db:prepare')

      assert_equal 'from main', psql('SELECT body FROM notes', copy).strip
      assert_equal 'upload', File.read(File.join(worktree, 'storage/upload.txt'))
      assert File.exist?(marker)

      psql("INSERT INTO notes VALUES ('added later')", "#{prefix}_development")
      rails(worktree, 'db:prepare')

      assert_equal '1', psql('SELECT count(*) FROM notes', copy).strip

      rails(worktree, 'worktree:clone')

      assert_equal '2', psql('SELECT count(*) FROM notes', copy).strip
    end
  end

  def test_keeps_a_database_the_worktree_already_has
    with_databases do |prefix, _, worktree|
      copy = "#{prefix}_development_#{Offshoot::Git.name_for(worktree)}"
      psql("CREATE DATABASE #{copy}")
      psql("CREATE TABLE notes (body text); INSERT INTO notes VALUES ('made here')", copy)

      output = rails(worktree, 'worktree:setup')

      assert_match "Keeping #{copy}", output
      assert_equal 'made here', psql('SELECT body FROM notes', copy).strip
    end
  end

  # Without the suffix, a worktree reads the main checkout's database.
  def test_never_replaces_the_main_checkouts_database_with_a_copy_of_itself
    with_databases(suffix: '') do |prefix, _, worktree|
      %w[worktree:setup worktree:clone].each do |task|
        _, error, status = run_task(worktree, task)

        refute_predicate status, :success?
        assert_match "#{prefix}_development, the same as the main checkout's", error
        assert_equal 'from main', psql('SELECT body FROM notes', "#{prefix}_development").strip
      end
    end
  end

  def test_prunes_a_deleted_worktrees_databases_and_nothing_else
    with_databases do |prefix, main, worktree|
      name = Offshoot::Git.name_for(worktree)
      copy = "#{prefix}_development_#{name}"
      rails(worktree, 'worktree:setup')
      rails(worktree, 'db:prepare', 'RAILS_ENV' => 'test')
      # Named like a worktree's copy, but not by Offshoot.
      psql("CREATE DATABASE #{prefix}_development_backup_abcdef")
      git('-C', main, 'worktree', 'remove', '--force', worktree)

      assert_includes databases, copy
      assert_includes databases, "#{prefix}_test_#{name}"

      rails(main, 'worktree:setup')

      refute_includes databases, copy
      refute_includes databases, "#{prefix}_test_#{name}"
      assert_includes databases, "#{prefix}_development"
      assert_includes databases, "#{prefix}_development_backup_abcdef"
    end
  end

  # Checked for every database before anything is replaced. PostgreSQL
  # would cut the name short, to one cleanup wouldn't find.
  def test_refuses_any_database_name_postgresql_would_cut_short_and_replaces_nothing
    with_databases do |prefix, _, worktree|
      name = Offshoot::Git.name_for(worktree)
      config = File.join(worktree, 'config/database.yml')
      File.write(config, File.read(config).sub("#{prefix}_test", "#{prefix}_test_#{'x' * 25}"))
      FileUtils.mkdir_p(File.join(worktree, 'storage'))
      File.write(File.join(worktree, 'storage/own.txt'), 'own')

      _, error, status = run_task(worktree, 'worktree:clone')

      refute_predicate status, :success?
      assert_match(/PostgreSQL cuts names to 63 bytes, and #{prefix}_test_x+_#{name} has 6\d/, error)
      refute_includes databases, "#{prefix}_development_#{name}"
      assert_equal ['own.txt'], Dir.children(File.join(worktree, 'storage'))
    end
  end

  private

  def app_files(prefix = 'offshoot_unused', suffix: '<%= ENV["OFFSHOOT_SUFFIX"] %>')
    {
      'config.ru' => '',
      'Rakefile' => "require_relative \"config/application\"\nRails.application.load_tasks\n",
      'config/application.rb' => <<~RUBY,
        require "rails"
        require "action_controller/railtie"
        require "active_record/railtie"
        require "offshoot"

        module Dummy
          class Application < Rails::Application
            config.load_defaults 8.1
            config.eager_load = false
            config.logger = Logger.new(nil)
          end
        end
      RUBY
      'config/initializers/inflections.rb' => %(Rails.autoloaders.main.inflector.inflect("api_client" => "APIClient")\n),
      'app/models/api_client.rb' => "class APIClient\nend\n",
      'config/environment.rb' => "require_relative \"application\"\nRails.application.initialize!\n",
      'config/database.yml' => <<~YAML,
        development:
          adapter: postgresql
          database: #{prefix}_development#{suffix}
        test:
          adapter: postgresql
          database: #{prefix}_test#{suffix}
      YAML
      'tmp/local_secret.txt' => SecureRandom.hex(64)
    }
  end

  def environment
    # A database URL from the shell would replace the test app's own names.
    {
      'BUNDLE_GEMFILE' => GEMFILE, 'RAILS_ENV' => 'development', 'RUBYOPT' => "-I#{LIB}",
      'DATABASE_URL' => nil, 'PRIMARY_DATABASE_URL' => nil
    }
  end

  def boot(root, env = {})
    script = <<~RUBY
      require "bundler/setup"
      require "json"
      require "./config/environment"
      secret = File.join(Rails.root, "tmp/local_secret.txt")
      puts JSON.generate(
        session_key: Rails.application.config.session_options[:key],
        suffix: ENV["OFFSHOOT_SUFFIX"],
        secret: Rails.application.secret_key_base,
        linked: File.symlink?(secret),
        inflected: defined?(APIClient)
      )
    RUBY
    output, error, status = Open3.capture3(environment.merge(env), 'ruby', '-e', script, chdir: root)
    assert_predicate status, :success?, error
    JSON.parse(output.lines.last)
  end

  # A repository whose main checkout has a development database with one
  # note and one stored file.
  def with_databases(**)
    need system('pg_isready', '-q', out: File::NULL, err: File::NULL), "PostgreSQL isn't running"

    prefix = "offshoot_#{SecureRandom.hex(4)}"
    with_repository(app_files(prefix, **)) do |main, worktree|
      psql("CREATE DATABASE #{prefix}_development")
      psql("CREATE TABLE notes (body text); INSERT INTO notes VALUES ('from main')", "#{prefix}_development")
      FileUtils.mkdir_p(File.join(main, 'storage'))
      File.write(File.join(main, 'storage/upload.txt'), 'upload')
      yield prefix, main, worktree
    ensure
      databases.grep(/\A#{prefix}/).each { |database| psql("DROP DATABASE #{database} WITH (FORCE)") }
    end
  end

  def rails(root, task, env = {})
    output, error, status = run_task(root, task, env)
    assert_predicate status, :success?, error
    output
  end

  def run_task(root, task, env = {})
    script = "require 'bundler/setup'; require 'rake'; load 'Rakefile'; Rake::Task[#{task.inspect}].invoke"
    Open3.capture3(environment.merge(env), 'ruby', '-e', script, chdir: root)
  end

  def psql(sql, database = 'postgres')
    output, error, status = Open3.capture3('psql', '-X', '-qAt', '-d', database, '-c', sql)
    raise error unless status.success?

    output
  end

  def databases
    psql('SELECT datname FROM pg_database').split("\n")
  end
end

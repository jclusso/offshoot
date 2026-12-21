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
      marker = File.join(worktree, "tmp/offshoot_copied_#{name}")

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

  def test_prunes_a_deleted_worktrees_databases_and_nothing_else
    with_databases do |prefix, main, worktree|
      copy = "#{prefix}_development_#{Offshoot::Git.name_for(worktree)}"
      rails(worktree, 'worktree:setup')
      # Named like a worktree's copy, but not by Offshoot.
      psql("CREATE DATABASE #{prefix}_development_backup_abcdef")
      git('-C', main, 'worktree', 'remove', '--force', worktree)

      rails(main, 'worktree:setup')

      refute_includes databases, copy
      assert_includes databases, "#{prefix}_development"
      assert_includes databases, "#{prefix}_development_backup_abcdef"
    end
  end

  private

  def app_files(prefix = 'offshoot_unused')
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
          database: #{prefix}_development<%= ENV["OFFSHOOT_SUFFIX"] %>
        test:
          adapter: postgresql
          database: #{prefix}_test<%= ENV["OFFSHOOT_SUFFIX"] %>
      YAML
      'tmp/local_secret.txt' => SecureRandom.hex(64)
    }
  end

  def environment
    { 'BUNDLE_GEMFILE' => GEMFILE, 'RAILS_ENV' => 'development', 'RUBYOPT' => "-I#{LIB}" }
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
  def with_databases
    skip "PostgreSQL isn't running" unless system('pg_isready', '-q', out: File::NULL, err: File::NULL)

    prefix = "offshoot_#{SecureRandom.hex(4)}"
    with_repository(app_files(prefix)) do |main, worktree|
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
    script = "require 'bundler/setup'; require 'rake'; load 'Rakefile'; Rake::Task[#{task.inspect}].invoke"
    output, error, status = Open3.capture3(environment.merge(env), 'ruby', '-e', script, chdir: root)
    assert_predicate status, :success?, error
    output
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

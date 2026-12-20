require "test_helper"
require "open3"
require "securerandom"

# Boots a small Rails app in the main checkout and a worktree of a real
# repository, each in a process of its own.
class RailsAppTest < Minitest::Test
  LIB = File.expand_path("../../lib", __dir__)
  GEMFILE = File.expand_path("../../Gemfile", __dir__)

  def test_a_worktree_gets_its_own_session_cookie_and_the_main_checkouts_secret
    with_repository(app_files) do |main, worktree|
      main_state = boot(main)
      state = boot(worktree)
      name = Offshoot::Git.name_for(worktree)

      assert_equal "_dummy_session", main_state["session_key"]
      assert_equal "_dummy_session_#{name}", state["session_key"]
      assert_equal "_#{name}", state["suffix"]
      assert state["linked"]
      assert_equal main_state["secret"], state["secret"]
    end
  end

  def test_copies_the_main_checkouts_database_and_prunes_it_after_the_worktree_is_gone
    skip "PostgreSQL isn't running" unless system("pg_isready", "-q", out: File::NULL, err: File::NULL)

    prefix = "offshoot_#{SecureRandom.hex(4)}"
    with_repository(app_files(prefix)) do |main, worktree|
      psql("CREATE DATABASE #{prefix}_development")
      psql("CREATE TABLE notes (body text); INSERT INTO notes VALUES ('from main')", "#{prefix}_development")
      FileUtils.mkdir_p(File.join(main, "storage"))
      File.write(File.join(main, "storage/upload.txt"), "upload")
      copy = "#{prefix}_development_#{Offshoot::Git.name_for(worktree)}"

      rails(worktree, "worktree:clone")

      assert_equal "from main", psql("SELECT body FROM notes", copy).strip
      assert_equal "upload", File.read(File.join(worktree, "storage/upload.txt"))
      assert File.exist?(File.join(worktree, "tmp/offshoot_copied_#{Offshoot::Git.name_for(worktree)}"))

      # Named like a worktree's copy, but not by Offshoot.
      psql("CREATE DATABASE #{prefix}_development_backup_abcdef")
      git("-C", main, "worktree", "remove", "--force", worktree)
      rails(main, "worktree:prune")

      refute_includes databases, copy
      assert_includes databases, "#{prefix}_development"
      assert_includes databases, "#{prefix}_development_backup_abcdef"
    ensure
      databases.grep(/\A#{prefix}/).each { |database| psql("DROP DATABASE #{database} WITH (FORCE)") }
    end
  end

  private

  def app_files(prefix = "offshoot_unused")
    {
      "config.ru" => "",
      "Rakefile" => "require_relative \"config/application\"\nRails.application.load_tasks\n",
      "config/application.rb" => <<~RUBY,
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
      "config/environment.rb" => "require_relative \"application\"\nRails.application.initialize!\n",
      "config/database.yml" => <<~YAML,
        development:
          adapter: postgresql
          database: #{prefix}_development<%= ENV["OFFSHOOT_SUFFIX"] %>
        test:
          adapter: postgresql
          database: #{prefix}_test<%= ENV["OFFSHOOT_SUFFIX"] %>
      YAML
      "tmp/local_secret.txt" => SecureRandom.hex(64)
    }
  end

  def environment
    { "BUNDLE_GEMFILE" => GEMFILE, "RAILS_ENV" => "development", "RUBYOPT" => "-I#{LIB}" }
  end

  def boot(root)
    script = <<~RUBY
      require "bundler/setup"
      require "json"
      require "./config/environment"
      secret = File.join(Rails.root, "tmp/local_secret.txt")
      puts JSON.generate(
        session_key: Rails.application.config.session_options[:key],
        suffix: ENV["OFFSHOOT_SUFFIX"],
        secret: Rails.application.secret_key_base,
        linked: File.symlink?(secret)
      )
    RUBY
    output, error, status = Open3.capture3(environment, "ruby", "-e", script, chdir: root)
    assert status.success?, error
    JSON.parse(output.lines.last)
  end

  def rails(root, task)
    script = "require 'bundler/setup'; require 'rake'; load 'Rakefile'; Rake::Task[#{task.inspect}].invoke"
    _, error, status = Open3.capture3(environment, "ruby", "-e", script, chdir: root)
    assert status.success?, error
  end

  def psql(sql, database = "postgres")
    output, error, status = Open3.capture3("psql", "-X", "-qAt", "-d", database, "-c", sql)
    raise error unless status.success?

    output
  end

  def databases
    psql("SELECT datname FROM pg_database").split("\n")
  end
end

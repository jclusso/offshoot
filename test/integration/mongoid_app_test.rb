require 'test_helper'
require 'open3'
require 'securerandom'
require 'socket'

# Runs a small Mongoid app against a MongoDB that the app's own compose file
# starts, so it needs Docker.
class MongoidAppTest < Minitest::Test
  LIB = File.expand_path('../../lib', __dir__)
  GEMFILE = File.expand_path('../../Gemfile', __dir__)

  def test_copies_the_main_checkouts_database_and_drops_it_with_the_worktree
    with_app do |prefix, main, worktree|
      name = Offshoot::Git.name_for(worktree)
      copy = "#{prefix}_development_#{name}"

      # Booting starts the MongoDB the compose file defines.
      run_in(main, %(Note.create!(body: "from main"); true))
      output = rails(worktree, 'worktree:setup')

      assert_match "Copying #{prefix}_development to #{copy}", output
      assert_equal [copy, ['from main']], run_in(worktree, '[Note.collection.database.name, Note.pluck(:body)]')
      assert_includes run_in(worktree, "Note.collection.indexes.map { |index| index['name'] }"), 'body_1'

      run_in(main, %(Note.create!(body: "added later"); true))
      rails(worktree, 'worktree:setup')

      assert_equal 1, run_in(worktree, 'Note.count')

      rails(worktree, 'worktree:clone')

      assert_equal 2, run_in(worktree, 'Note.count')

      # A parallel test worker's database, and one that only looks like a copy.
      run_in(worktree, "Note.create!(body: 'test'); true", 'RAILS_ENV' => 'test', 'TEST_WORKER' => '3')
      run_in(main, "Mongoid.default_client.use('#{prefix}_development_backup_abcdef')[:notes].insert_one(body: 'kept'); true")
      git('-C', main, 'worktree', 'remove', '--force', worktree)
      rails(main, 'worktree:setup')
      left = run_in(main, 'Mongoid.default_client.database_names').grep(/\A#{prefix}/)

      assert_equal ["#{prefix}_development", "#{prefix}_development_backup_abcdef"], left.sort
    end
  end

  # Without the suffix, a worktree reads the main checkout's database.
  def test_never_replaces_the_main_checkouts_database_with_a_copy_of_itself
    with_app(suffix: '') do |prefix, main, worktree|
      run_in(main, %(Note.create!(body: "from main"); true))

      %w[worktree:setup worktree:clone].each do |task|
        _, error, status = run_task(worktree, task)

        refute_predicate status, :success?
        assert_match "#{prefix}_development, the same as the main checkout's", error
        assert_equal ['from main'], run_in(main, 'Note.pluck(:body)')
      end
    end
  end

  private

  def with_app(**)
    need system('docker', 'info', out: File::NULL, err: File::NULL), "Docker isn't running"

    prefix = "offshoot_#{SecureRandom.hex(4)}"
    with_repository(app_files(prefix, free_port, **)) do |main, worktree|
      yield prefix, main, worktree
    ensure
      system('docker', 'compose', '-p', prefix, 'down', out: File::NULL, err: File::NULL)
    end
  end

  def free_port
    server = TCPServer.new('127.0.0.1', 0)
    server.addr[1]
  ensure
    server.close
  end

  def app_files(prefix, port, suffix: '<%= ENV["OFFSHOOT_SUFFIX"] %>')
    {
      'config.ru' => '',
      'Rakefile' => "require_relative \"config/application\"\nRails.application.load_tasks\n",
      'config/application.rb' => <<~RUBY,
        require "rails"
        require "action_controller/railtie"
        require "mongoid"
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
      'app/models/note.rb' => <<~RUBY,
        class Note
          include Mongoid::Document

          field :body, type: String
          index body: 1
        end
      RUBY
      'config/mongoid.yml' => <<~YAML,
        development:
          clients:
            default:
              database: #{prefix}_development#{suffix}
              hosts: ["localhost:#{port}"]
        test:
          clients:
            default:
              database: #{prefix}_test#{suffix}_<%= ENV["TEST_WORKER"] %>
              hosts: ["localhost:#{port}"]
      YAML
      # Data on tmpfs, so stopping the container leaves nothing behind.
      'compose.yaml' => <<~YAML
        name: #{prefix}
        x-offshoot:
          worktree: []
        services:
          mongo:
            image: mongo:8
            tmpfs: [/data/db, /data/configdb]
            ports: ["127.0.0.1:#{port}:27017"]
            healthcheck:
              test: [CMD, mongosh, --quiet, --eval, "db.runCommand({ ping: 1 }).ok"]
              interval: 1s
              retries: 60
      YAML
    }
  end

  # CI is unset so that booting the app starts the compose services.
  def environment
    { 'BUNDLE_GEMFILE' => GEMFILE, 'RAILS_ENV' => 'development', 'RUBYOPT' => "-I#{LIB}", 'CI' => nil }
  end

  def rails(root, task)
    output, error, status = run_task(root, task)
    assert_predicate status, :success?, error
    output
  end

  def run_task(root, task)
    script = "require 'bundler/setup'; require 'rake'; load 'Rakefile'; Rake::Task[#{task.inspect}].invoke"
    Open3.capture3(environment, 'ruby', '-e', script, chdir: root)
  end

  # Evaluates code in the app and returns its value.
  def run_in(root, code, env = {})
    script = <<~RUBY
      require "bundler/setup"
      require "json"
      require "./config/environment"
      puts JSON.generate("value" => (#{code}))
    RUBY
    output, error, status = Open3.capture3(environment.merge(env), 'ruby', '-e', script, chdir: root)
    assert_predicate status, :success?, error
    JSON.parse(output.lines.last)['value']
  end
end

require 'test_helper'
require 'generators/offshoot/install/install_generator'

class Offshoot::InstallGeneratorTest < Minitest::Test
  SUFFIX = '<%= ENV["OFFSHOOT_SUFFIX"] %>'.freeze

  FOREMAN_DEV = <<~SH.freeze
    #!/usr/bin/env sh

    if ! gem list foreman -i --silent; then
      echo "Installing foreman..."
      gem install foreman
    fi

    # Default to port 3000 if not specified
    export PORT="${PORT:-3000}"

    # Let the debug gem allow remote connections,
    # but avoid loading until `debugger` is called
    export RUBY_DEBUG_OPEN="true"
    export RUBY_DEBUG_LAZY="true"

    exec foreman start -f Procfile.dev "$@"
  SH

  DATABASE = <<~YAML.freeze
    default: &default
      adapter: postgresql
      database: shop_default

    development:
      primary:
        <<: *default
        database: shop_development # the main one
      queue:
        <<: *default
        database: "shop_development_queue"

    test:
      <<: *default
      database: shop_test<%= ENV["TEST_ENV_NUMBER"] %>

    production:
      <<: *default
      database: shop_production
  YAML

  def test_suffixes_development_and_test_database_names
    generate('config/database.yml' => DATABASE) do |root|
      config = File.read(File.join(root, 'config/database.yml'))

      assert_includes config, "database: shop_development#{SUFFIX} # the main one\n"
      assert_includes config, %(database: "shop_development_queue#{SUFFIX}"\n)
      assert_includes config, %(database: shop_test#{SUFFIX}<%= ENV["TEST_ENV_NUMBER"] %>\n)
      assert_includes config, "database: shop_default\n"
      assert_includes config, "database: shop_production\n"
    end
  end

  def test_suffixes_mongoid_database_names
    mongoid = "development:\n  clients:\n    default:\n      database: shop_development\n      hosts:\n        - localhost:27017\n"
    generate('config/mongoid.yml' => mongoid) do |root|
      assert_includes File.read(File.join(root, 'config/mongoid.yml')), "database: shop_development#{SUFFIX}\n"
    end
  end

  def test_keeps_the_separator_before_a_test_workers_number
    mongoid = "test:\n  clients:\n    default:\n      database: shop_test_<%= ENV['TEST_WORKER'] %>\n"
    generate('config/mongoid.yml' => mongoid) do |root|
      assert_includes File.read(File.join(root, 'config/mongoid.yml')), "database: shop_test#{SUFFIX}_<%= ENV['TEST_WORKER'] %>\n"
    end
  end

  def test_leaves_names_it_cannot_change_for_you
    database = "development:\n  database: <%= name %>\n  alt: storage/development.sqlite3\n"
    output = generate('config/database.yml' => database) do |root|
      assert_equal database, File.read(File.join(root, 'config/database.yml'))
    end

    assert_match(/manual.*config\/database.yml.*<%= name %>/, output)
  end

  def test_leaves_an_environment_named_with_a_hyphen_alone
    database = "development:\n  database: shop\nproduction-us:\n  database: live\n"
    generate('config/database.yml' => database) do |root|
      assert_equal "development:\n  database: shop#{SUFFIX}\nproduction-us:\n  database: live\n",
                   File.read(File.join(root, 'config/database.yml'))
    end
  end

  def test_says_which_environment_has_no_name_to_change
    database = "development:\n  database: shop\ntest:\n  url: postgres://localhost/shop_test\n"
    output = generate('config/database.yml' => database) do |root|
      assert_includes File.read(File.join(root, 'config/database.yml')), "database: shop#{SUFFIX}\n"
    end

    assert_match(/manual.*database.yml.*the test database name/, output)
    refute_match(/the development database name/, output)
  end

  def test_a_quoted_key_starts_another_section
    database = %(development:\n  database: shop\n"production-us":\n  database: live\n)
    generate('config/database.yml' => database) do |root|
      assert_equal %(development:\n  database: shop#{SUFFIX}\n"production-us":\n  database: live\n),
                   File.read(File.join(root, 'config/database.yml'))
    end
  end

  def test_pretending_changes_no_database_names
    output = generate({ 'config/database.yml' => DATABASE }, '--pretend') do |root|
      assert_equal DATABASE, File.read(File.join(root, 'config/database.yml'))
    end

    assert_match(/insert.*config\/database.yml/, output)
  end

  def test_leaves_sqlite_alone
    database = "development:\n  adapter: sqlite3\n  database: storage/development.sqlite3\n"
    output = generate('config/database.yml' => database) do |root|
      assert_equal database, File.read(File.join(root, 'config/database.yml'))
    end

    refute_match(/manual.*database.yml/, output)
  end

  def test_starts_foreman_through_offshoot
    generate('bin/dev' => FOREMAN_DEV) do |root|
      dev = File.read(File.join(root, 'bin/dev'))

      assert_includes dev, %(exec bundle exec offshoot foreman start -f Procfile.dev "$@"\n)
      refute_includes dev, 'PORT'
      assert_includes dev, %(  gem install foreman\nfi\n\n# Let the debug gem)
    end
  end

  def test_starts_the_rails_server_through_offshoot
    generate('bin/dev' => %(#!/usr/bin/env ruby\nexec "./bin/rails", "server", *ARGV\n)) do |root|
      assert_includes File.read(File.join(root, 'bin/dev')), %(exec "bundle", "exec", "offshoot", "./bin/rails", "server", *ARGV\n)
    end
  end

  def test_running_it_twice_changes_nothing_more
    generate('config/database.yml' => DATABASE, 'bin/dev' => FOREMAN_DEV) do |root|
      first = %w[config/database.yml bin/dev].map { |file| File.read(File.join(root, file)) }
      capture_io { Offshoot::Generators::InstallGenerator.start([], destination_root: root) }

      assert_equal first, %w[config/database.yml bin/dev].map { |file| File.read(File.join(root, file)) }
    end
  end

  def test_adds_the_setup_step_to_apps_without_active_record
    setup = %(FileUtils.chdir APP_ROOT do\n  system! "bin/rails db:mongoid:create_indexes"\n\n  puts "\\n== Removing old logs and tempfiles =="\n  system! "bin/rails log:clear tmp:clear"\nend\n)
    generate('config/mongoid.yml' => "development:\n", 'bin/setup' => setup) do |root|
      assert_includes File.read(File.join(root, 'bin/setup')),
                      %(  puts "\\n== Preparing worktree =="\n  system! "bin/rails worktree:setup"\n\n  puts "\\n== Removing old logs)
    end
  end

  def test_leaves_bin_setup_alone_with_active_record
    setup = %(  system! "bin/rails db:prepare"\n\n  puts "\\n== Removing old logs and tempfiles =="\n)
    generate('config/database.yml' => DATABASE, 'bin/setup' => setup) do |root|
      assert_equal setup, File.read(File.join(root, 'bin/setup'))
    end
  end

  def test_suggests_compose_only_to_an_app_that_has_not_opted_in
    services = "services:\n  redis:\n    image: redis\n"

    assert_match 'x-offshoot: {}', generate('compose.yaml' => services) { nil }
    refute_match 'x-offshoot', generate('compose.yaml' => "x-offshoot: {}\n#{services}") { nil }
    refute_match 'x-offshoot', generate('bin/dev' => FOREMAN_DEV) { nil }
  end

  private

  def generate(files, *arguments)
    Dir.mktmpdir do |root|
      files.each do |path, content|
        FileUtils.mkdir_p(File.dirname(File.join(root, path)))
        File.write(File.join(root, path), content)
      end
      output, = capture_io { Offshoot::Generators::InstallGenerator.start(arguments, destination_root: root) }
      yield root
      return output
    end
  end
end

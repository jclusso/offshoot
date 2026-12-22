require 'test_helper'

class Offshoot::DatabasesTest < Minitest::Test
  GONE = %w[old_fedcba].freeze

  # An app's config, as database.yml or mongoid.yml would name each
  # checkout's databases.
  NAMES = lambda do |name|
    suffix = name ? "_#{name}" : ''
    ["shop_development#{suffix}", "shop_development_queue#{suffix}", "shop_test#{suffix}"]
  end

  def test_finds_a_deleted_worktrees_databases
    databases = %w[shop_development_old_fedcba shop_development_queue_old_fedcba shop_test_old_fedcba]

    assert_equal databases, Offshoot::Databases.left_by(databases, GONE, &NAMES)
  end

  def test_finds_a_deleted_worktrees_parallel_test_databases
    databases = %w[shop_test_old_fedcba-0 shop_test_old_fedcba_1 shop_test_old_fedcba2]

    assert_equal databases, Offshoot::Databases.left_by(databases, GONE, &NAMES)
  end

  def test_follows_the_shape_of_the_apps_own_names
    names = ->(name) { ["shop_test#{"_#{name}" if name}_"] }
    databases = %w[shop_test_old_fedcba_ shop_test_old_fedcba_3 shop_test_ shop_test_3 shop_test_live_123abc_3]

    assert_equal %w[shop_test_old_fedcba_ shop_test_old_fedcba_3], Offshoot::Databases.left_by(databases, GONE, &names)
  end

  def test_leaves_every_other_database
    databases = %w[
      shop_development shop_test-1 shop_development_feature_123abc
      shop_development_backup_202412 shop_development_old_fedcba_backup blog_development_old_fedcba
      shop_development_old_fedcba_123456
    ]

    assert_empty Offshoot::Databases.left_by(databases, GONE, &NAMES)
  end

  def test_never_drops_a_database_the_main_checkout_uses
    unsuffixed = ->(name) { ["shop_development#{"_#{name}" if name}", 'shop_test'] }
    databases = %w[shop_test shop_test_1 shop_development_old_fedcba]

    assert_equal %w[shop_development_old_fedcba], Offshoot::Databases.left_by(databases, GONE, &unsuffixed)
  end

  def test_leaves_a_main_checkout_database_named_like_a_test_workers
    names = ->(name) { ["shop#{"_#{name}" if name}", 'shop_old_fedcba_1'] }
    databases = %w[shop_old_fedcba shop_old_fedcba_1]

    assert_equal %w[shop_old_fedcba], Offshoot::Databases.left_by(databases, GONE, &names)
  end

  def test_refuses_to_copy_a_database_onto_itself
    error = assert_raises(Offshoot::Error) do
      Offshoot::Databases.ensure_separate('shop_development', 'shop_development', 'config/database.yml')
    end

    assert_match 'OFFSHOOT_SUFFIX', error.message
    assert_nil Offshoot::Databases.ensure_separate('shop_development', 'shop_development_old_fedcba', 'config/database.yml')
  end

  # A copy is made inside one server.
  def test_refuses_a_database_service_that_each_worktree_runs
    Dir.mktmpdir do |root|
      File.write(File.join(root, 'compose.yaml'), <<~YAML)
        x-offshoot:
          worktree: [db]
        services:
          db:
            image: postgres
            ports: ["127.0.0.1:${DB_PORT:-45432}:5432"]
          search:
            image: search
            ports: ["127.0.0.1:49200:9200"]
      YAML
      Offshoot.root = root

      with_env('DB_PORT' => nil) do
        error = assert_raises(Offshoot::Error) { Offshoot::Databases.service_for('localhost', 45_432) }

        assert_match "take db out of x-offshoot's worktree list", error.message
        assert_equal ['search', 9200], Offshoot::Databases.service_for('127.0.0.1', 49_200)
        assert_nil Offshoot::Databases.service_for('db.internal', 45_432)
      end
    ensure
      Offshoot.root = Dir.pwd
    end
  end
end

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
    ]

    assert_empty Offshoot::Databases.left_by(databases, GONE, &NAMES)
  end

  def test_never_drops_a_database_the_main_checkout_uses
    unsuffixed = ->(name) { ["shop_development#{"_#{name}" if name}", 'shop_test'] }
    databases = %w[shop_test shop_test_1 shop_development_old_fedcba]

    assert_equal %w[shop_development_old_fedcba], Offshoot::Databases.left_by(databases, GONE, &unsuffixed)
  end
end

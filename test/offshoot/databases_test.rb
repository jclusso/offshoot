require "test_helper"

class Offshoot::DatabasesTest < Minitest::Test
  MAINS = %w[shop_development shop_development_queue shop_test].freeze
  GONE = %w[old_fedcba].freeze

  def test_finds_a_worktrees_databases
    databases = %w[shop_development_old_fedcba shop_development_queue_old_fedcba shop_test_old_fedcba]

    assert_equal databases, Offshoot::Databases.named_for(databases, MAINS, GONE)
  end

  def test_finds_a_worktrees_parallel_test_databases
    databases = %w[shop_test_old_fedcba-0 shop_test_old_fedcba_1 shop_test_old_fedcba2]

    assert_equal databases, Offshoot::Databases.named_for(databases, MAINS, GONE)
  end

  def test_leaves_every_other_database
    databases = %w[
      shop_development shop_test-1 shop_development_feature_123abc
      shop_development_backup_202412 shop_development_old_fedcba_backup blog_development_old_fedcba
    ]

    assert_empty Offshoot::Databases.named_for(databases, MAINS, GONE)
  end
end

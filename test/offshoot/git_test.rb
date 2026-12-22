require 'test_helper'

class Offshoot::GitTest < Minitest::Test
  def test_name_is_the_folder_name_and_a_path_hash
    name = Offshoot::Git.name_for('/projects/My App.v2')

    assert_match(/\Amy_app_v2_\h{6}\z/, name)
  end

  def test_name_shortens_long_folder_names
    name = Offshoot::Git.name_for("/projects/#{'a' * 40}")

    assert_equal "#{'a' * 20}_", name[0, 21]
    assert_equal 27, name.length
  end

  def test_similar_folders_get_different_names
    refute_equal Offshoot::Git.name_for('/one/feature'), Offshoot::Git.name_for('/two/feature')
  end

  def test_finds_the_main_checkout_from_a_worktree
    with_repository do |main, worktree|
      assert Offshoot::Git.worktree?(worktree)
      refute Offshoot::Git.worktree?(main)
      assert_equal main, Offshoot::Git.main_checkout(worktree)
      assert_equal main, Offshoot::Git.main_checkout(main)
      assert_equal File.join(main, '.git'), Offshoot::Git.common_dir(worktree)
    end
  end

  def test_a_submodule_is_not_a_worktree
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, 'modules/lib'))
      File.write(File.join(dir, 'checkout/.git').tap { FileUtils.mkdir_p(File.dirname(it)) }, "gitdir: ../modules/lib\n")

      refute Offshoot::Git.worktree?(File.join(dir, 'checkout'))
    end
  end

  def test_lists_worktrees_that_still_exist
    with_repository do |main, worktree|
      gone = File.join(File.dirname(main), 'gone')
      git('-C', main, 'worktree', 'add', '-q', gone)
      FileUtils.rm_rf(gone)

      assert_equal [main, worktree].sort, Offshoot::Git.worktrees(worktree).sort
    end
  end

  def test_a_git_directory_kept_apart_from_its_checkout_is_its_own
    Dir.mktmpdir do |dir|
      store = File.join(File.realpath(dir), 'store')
      checkout = File.join(File.realpath(dir), 'checkout')
      git('init', '-q', "--separate-git-dir=#{store}", checkout)

      refute Offshoot::Git.worktree?(checkout)
      assert_equal store, Offshoot::Git.common_dir(checkout)
    end
  end
end

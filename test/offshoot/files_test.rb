require 'test_helper'

class Offshoot::FilesTest < Minitest::Test
  def test_copies_into_an_empty_folder
    with_folders do |source, target|
      FileUtils.mkdir_p(target)
      FileUtils.touch(File.join(target, '.keep'))

      assert Offshoot::Files.copy(source, target)
      assert_equal 'photo', File.read(File.join(target, 'ab/photo.jpg'))
    end
  end

  def test_keeps_a_folder_that_has_files
    with_folders do |source, target|
      FileUtils.mkdir_p(target)
      File.write(File.join(target, 'own.txt'), 'own')

      refute Offshoot::Files.copy(source, target)
      refute File.exist?(File.join(target, 'ab/photo.jpg'))
    end
  end

  def test_replaces_a_folders_files
    with_folders do |source, target|
      FileUtils.mkdir_p(target)
      File.write(File.join(target, 'own.txt'), 'own')

      assert Offshoot::Files.copy(source, target, replace: true)
      assert File.exist?(File.join(target, 'ab/photo.jpg'))
      refute File.exist?(File.join(target, 'own.txt'))
    end
  end

  def test_skips_a_missing_source
    with_folders do |source, target|
      refute Offshoot::Files.copy(File.join(source, 'missing'), target)
    end
  end

  def test_links_in_place_of_a_file_of_its_own
    with_folders do |source, target|
      secret = File.join(source, 'secret.txt')
      File.write(secret, 'main')
      link = File.join(target, 'tmp/secret.txt')
      FileUtils.mkdir_p(File.dirname(link))
      File.write(link, 'own')

      _, err = capture_io { assert Offshoot::Files.link(secret, link) }

      assert_equal secret, File.readlink(link)
      assert_match 'in place of its own copy', err
    end
  end

  def test_leaves_a_link_in_place
    with_folders do |source, target|
      secret = File.join(source, 'secret.txt')
      File.write(secret, 'main')
      link = File.join(target, 'secret.txt')
      Offshoot::Files.link(secret, link)

      refute Offshoot::Files.link(secret, link)
    end
  end

  def test_links_nothing_when_the_source_is_missing
    with_folders do |source, target|
      refute Offshoot::Files.link(File.join(source, 'missing.txt'), File.join(target, 'missing.txt'))
      refute File.exist?(File.join(target, 'missing.txt'))
    end
  end

  def test_leaves_a_folder_linked_to_the_source_alone
    with_folders do |source, target|
      File.symlink(source, target)

      refute Offshoot::Files.copy(source, target, replace: true)
      assert_equal 'photo', File.read(File.join(source, 'ab/photo.jpg'))
    end
  end

  def test_leaves_a_file_reached_through_a_linked_folder_alone
    with_folders do |source, target|
      secret = File.join(source, 'secret.txt')
      File.write(secret, 'main')
      File.symlink(source, target)

      refute Offshoot::Files.link(secret, File.join(target, 'secret.txt'))
      refute File.symlink?(secret)
      assert_equal 'main', File.read(secret)
    end
  end

  private

  def with_folders
    Dir.mktmpdir do |dir|
      source = File.join(dir, 'source')
      FileUtils.mkdir_p(File.join(source, 'ab'))
      File.write(File.join(source, 'ab/photo.jpg'), 'photo')
      yield source, File.join(dir, 'target')
    end
  end
end

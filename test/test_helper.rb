require 'minitest/autorun'
require 'tmpdir'
require 'offshoot'

class Minitest::Test
  # A repository with one commit and a linked worktree, in a folder deleted
  # after the block.
  def with_repository(files = {})
    Dir.mktmpdir do |dir|
      dir = File.realpath(dir)
      main = File.join(dir, 'app')
      worktree = File.join(dir, 'app-feature')
      git('init', '-q', '-b', 'master', main)
      { 'README' => "app\n" }.merge(files).each do |path, content|
        FileUtils.mkdir_p(File.dirname(File.join(main, path)))
        File.write(File.join(main, path), content)
      end
      git('-C', main, 'add', '.')
      git('-C', main, '-c', 'user.name=Test', '-c', 'user.email=test@example.com', 'commit', '-q', '-m', 'Start')
      git('-C', main, 'worktree', 'add', '-q', worktree)
      yield main, worktree
    end
  end

  # Skips a test whose service isn't running. In CI that fails instead,
  # where a skipped test would pass for one that ran.
  def need(running, message)
    return if running

    ENV['CI'] ? flunk(message) : skip(message)
  end

  def git(*args)
    system('git', *args, exception: true, out: File::NULL, err: File::NULL)
  end

  def with_env(values)
    saved = ENV.to_h.slice(*values.keys)
    values.each { |key, value| ENV[key] = value }
    yield
  ensure
    values.each_key { |key| ENV[key] = saved[key] }
  end
end

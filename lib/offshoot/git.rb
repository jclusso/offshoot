require 'digest'

module Offshoot
  # Reads a checkout's layout from the files git writes, so it can run on
  # every boot without starting a git process.
  module Git
    # Short enough that a database name with a worktree's suffix stays under
    # PostgreSQL's 63 character limit.
    NAME_LENGTH = 20

    module_function

    # A linked worktree's .git is a file pointing at a directory that has a
    # commondir file. A submodule's .git is a file too, but its directory
    # has no commondir.
    def worktree?(root)
      gitdir = gitdir(root)
      !gitdir.nil? && File.file?(File.join(gitdir, 'commondir'))
    end

    # The folder name keeps the name readable. The path hash keeps worktrees
    # with similar folder names apart.
    def name_for(path)
      path = File.realpath(path) if File.exist?(path)
      base = File.basename(path).downcase.gsub(/[^a-z0-9]+/, '_')[0, NAME_LENGTH]
      "#{base}_#{Digest::SHA256.hexdigest(path)[0, 6]}"
    end

    # The repository directory every worktree shares.
    def common_dir(root)
      gitdir = gitdir(root)
      return File.join(root, '.git') unless gitdir

      # A submodule's git directory, or one kept apart from the checkout,
      # is its own.
      commondir = File.join(gitdir, 'commondir')
      File.file?(commondir) ? File.expand_path(File.read(commondir).strip, gitdir) : gitdir
    end

    def main_checkout(root)
      worktree?(root) ? File.dirname(common_dir(root)) : root
    end

    # Paths of the worktrees git lists that still exist, the main checkout's
    # included. Worktrees deleted without git stay listed until git prunes them.
    def worktrees(root)
      # -z keeps unusual paths unescaped.
      output = IO.popen(['git', '-C', root, 'worktree', 'list', '--porcelain', '-z'], &:read)
      paths = output.split("\0").filter_map { |line| line[/\Aworktree (.+)/m, 1] }
      # Without the list every worktree's data would look deleted.
      raise Error, 'Could not list git worktrees.' unless $?.success? && paths.any?

      paths.select { |path| File.directory?(path) }
    end

    def gitdir(root)
      git = File.join(root, '.git')
      return unless File.file?(git)

      path = File.read(git)[/\Agitdir: (.+)$/, 1]
      File.expand_path(path, root) if path
    end
  end
end

require 'fileutils'

module Offshoot
  module Files
    module_function

    # Copies source's contents into target unless target already has some.
    # On APFS, or a Linux filesystem with reflinks, the copy shares blocks
    # with the original until either side writes.
    def copy(source, target, replace: false)
      return false unless File.directory?(source)

      FileUtils.mkdir_p(target)
      # A target linked to the source is the source, and has nothing to copy.
      return false if File.realpath(source) == File.realpath(target)

      existing = Dir.children(target) - ['.keep']
      return false if existing.any? && !replace

      FileUtils.rm_rf(existing.map { |child| File.join(target, child) })
      [%w[cp -cR], %w[cp -R --reflink=auto], %w[cp -R]].any? do |command|
        system(*command, "#{source}/.", target, err: File::NULL)
      end || raise(Error, "Could not copy #{source} to #{target}.")
      true
    end

    # Links target to source, in place of a file of target's own.
    def link(source, target)
      return false unless File.exist?(source)
      # Already linked, or the same file through a linked folder.
      return false if File.exist?(target) && File.realpath(target) == File.realpath(source)

      replaced = File.exist?(target) || File.symlink?(target)
      FileUtils.mkdir_p(File.dirname(target))
      FileUtils.rm_f(target)
      File.symlink(source, target)
      warn "Linked #{target} to #{source} in place of its own copy." if replaced
      true
    rescue Errno::EEXIST
      # Another process booting in the same checkout linked it first.
      false
    end
  end
end

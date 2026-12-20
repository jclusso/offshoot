module Offshoot
  # A worktree as hooks see it.
  Worktree = Data.define(:name, :suffix, :slot, :port, :path)

  # Steps an app adds in config/offshoot.rb. Offshoot loads the file before
  # the app boots, so only the blocks may use the app's classes.
  #
  #   Offshoot.configure do |config|
  #     config.export { |worktree| ENV["SEARCH_PREFIX"] = worktree.name }
  #     config.after_copy { Product.reindex }
  #     config.prune { |stale| SearchIndex.names.each { SearchIndex.delete(it) if stale.(it[/_(\w+)\z/, 1]) } }
  #   end
  class Configuration
    attr_reader :export_hooks, :after_copy_hooks, :prune_hooks

    def initialize
      @export_hooks = []
      @after_copy_hooks = []
      @prune_hooks = []
    end

    # Runs in a worktree in every process, before the app reads its config,
    # with the worktree. For environment variables Offshoot doesn't set.
    def export(&block)
      @export_hooks << block
    end

    # Runs in a worktree after its data is copied.
    def after_copy(&block)
      @after_copy_hooks << block
    end

    # Runs in worktree:prune with a callable that is true for the name of a
    # deleted worktree whose data is being dropped.
    def prune(&block)
      @prune_hooks << block
    end
  end
end

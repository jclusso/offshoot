module Offshoot
  module Databases
    # Without a host, PostgreSQL connects over a socket on this machine.
    LOCAL_HOSTS = %w[localhost 127.0.0.1 ::1].freeze
    SUFFIX = '<%= ENV["OFFSHOOT_SUFFIX"] %>'.freeze

    module_function

    # The databases with one of these names, or one followed by a parallel
    # test worker's number, with or without a separator. The number is short,
    # so it is never another worktree's hash.
    def matching(databases, names)
      patterns = names.map { |name| /\A#{Regexp.escape(name)}(?:[-_]?\d{1,3})?\z/ }
      databases.select { |database| patterns.any? { |pattern| database.match?(pattern) } }
    end

    # A deleted worktree's databases: the names the app's config gives it,
    # read by the block, without any the main checkout uses too. So a
    # database whose name has no suffix is never dropped.
    def left_by(databases, gone)
      mains = yield(nil)
      matching(databases, gone.flat_map { |name| yield(name) }.uniq - mains) - mains
    end

    # A worktree whose config lacks the suffix reads the main checkout's
    # database, and a copy would drop it before copying it onto itself.
    def ensure_separate(source, target, file, hint = nil)
      return unless source == target

      raise Error, [
        "This worktree's development database is #{target}, the same as the main checkout's.",
        "Add #{SUFFIX} to its name in #{file}.", hint
      ].compact.join(' ')
    end

    # The compose service that publishes a database's port, and the port the
    # database listens on inside its container. nil when the database runs
    # anywhere else, so its client programs run on this machine.
    def service_for(host, port)
      service = (Offshoot.compose&.service_on(port) if LOCAL_HOSTS.include?(host))
      if service && Offshoot.compose.worktree_services.include?(service.first)
        # The copy is made inside one server, from one of its databases to another.
        raise Error, "Offshoot copies databases within one server, so take #{service.first} out of x-offshoot's worktree list."
      end

      service
    end
  end
end

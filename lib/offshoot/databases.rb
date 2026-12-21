module Offshoot
  module Databases
    # Without a host, PostgreSQL connects over a socket on this machine.
    LOCAL_HOSTS = %w[localhost 127.0.0.1 ::1].freeze

    module_function

    # The databases with one of these names, or one followed by a parallel
    # test worker's number, with or without a separator.
    def matching(databases, names)
      patterns = names.map { |name| /\A#{Regexp.escape(name)}(?:[-_]?\d+)?\z/ }
      databases.select { |database| patterns.any? { |pattern| database.match?(pattern) } }
    end

    # A deleted worktree's databases: the names the app's config gives it,
    # read by the block, without any the main checkout uses too. So a
    # database whose name has no suffix is never dropped.
    def left_by(databases, gone)
      mains = yield(nil)
      matching(databases, gone.flat_map { |name| yield(name) }.uniq - mains)
    end

    # The compose service that publishes a database's port, and the port the
    # database listens on inside its container. nil when the database runs
    # anywhere else, so its client programs run on this machine.
    def service_for(host, port)
      Offshoot.compose&.service_on(port) if LOCAL_HOSTS.include?(host)
    end
  end
end

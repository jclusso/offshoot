module Offshoot
  module Databases
    # Without a host, PostgreSQL connects over a socket on this machine.
    LOCAL_HOSTS = %w[localhost 127.0.0.1 ::1].freeze

    module_function

    # The databases named after a main checkout database plus one of names'
    # suffixes. Parallel test databases end in a number, with or without a
    # separator.
    def named_for(databases, mains, names)
      patterns = mains.product(names).map do |main, name|
        /\A#{Regexp.escape(main)}_#{Regexp.escape(name)}(?:[-_]?\d+)?\z/
      end
      databases.select { |database| patterns.any? { |pattern| database.match?(pattern) } }
    end

    # The compose service that publishes a database's port, and the port the
    # database listens on inside its container. nil when the database runs
    # anywhere else, so its client programs run on this machine.
    def service_for(host, port)
      Offshoot.compose&.service_on(port) if LOCAL_HOSTS.include?(host)
    end
  end
end

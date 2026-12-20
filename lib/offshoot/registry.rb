require "json"
require "socket"

module Offshoot
  # Kept in the repository's shared git directory, so every worktree sees it.
  #
  # Slots: each worktree gets a number that sets all its ports, a base port
  # plus the slot. The main checkout is slot 0. A deleted worktree's slot
  # goes to the next new one.
  #
  # Names: every worktree name Offshoot has given out. worktree:prune only
  # drops data named after one of these, so it never touches data Offshoot
  # didn't create.
  class Registry
    # Windows paths aren't always on a WSL shell's PATH.
    NETSH_PATHS = %w[netsh.exe /mnt/c/Windows/System32/netsh.exe].freeze

    class << self
      # Skips ports something else is already using.
      def port_free?(port)
        return false if windows_reserved_ports.any? { |range| range.cover?(port) }

        TCPServer.new("127.0.0.1", port).close
        true
      rescue Errno::EADDRINUSE, Errno::EACCES
        false
      end

      # Ranges Windows has reserved, which WSL can bind but Docker Desktop
      # can't publish. Empty anywhere but WSL.
      def windows_reserved_ports
        @windows_reserved_ports ||= parse_reserved_ports(netsh_excluded_ports)
      end

      # Administered exclusions, marked with `*`, only keep a range out of
      # Windows' dynamic ports and can still be bound.
      def parse_reserved_ports(output)
        rows = output.b.scan(/^[ \t]*(\d+)[ \t]+(\d+)[ \t\r]*$/)
        rows.map { |first, last| first.to_i..last.to_i }
      end

      def netsh_excluded_ports
        NETSH_PATHS.each do |netsh|
          return IO.popen(
            [netsh, "interface", "ipv4", "show", "excludedportrange", "protocol=tcp"],
            err: File::NULL, &:read
          )
        rescue SystemCallError
          next
        end
        ""
      end
    end

    def initialize(path)
      @path = path
    end

    # Records the worktree's name and returns its slot. bases are the ports
    # its ports are counted from; a slot is only given out when all of its
    # ports are free.
    def register(root, name, bases)
      update do |data|
        data["names"] |= [name]
        slots = data["slots"]
        slots[root] ||= (1..).find do |slot|
          !slots.value?(slot) && bases.all? { |base| self.class.port_free?(base + slot) }
        end
      end
    end

    # Worktree paths to slots, without deleted worktrees.
    def slots
      update { |data| data["slots"] }
    end

    def names
      update { |data| data["names"] }
    end

    def forget(names)
      update { |data| data["names"] -= names }
    end

    private

    def update
      File.open(@path, File::RDWR | File::CREAT) do |file|
        file.flock(File::LOCK_EX)
        data = file.size.zero? ? {} : JSON.parse(file.read)
        data["slots"] ||= {}
        data["names"] ||= []
        data["slots"].select! { |root, _| File.directory?(root) }
        result = yield data
        file.rewind
        file.write(JSON.pretty_generate(data))
        file.truncate(file.pos)
        result
      end
    end
  end
end

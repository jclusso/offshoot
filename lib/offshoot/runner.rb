require "open3"

module Offshoot
  # Runs a database's client programs on this machine, or inside the compose
  # service that runs the database.
  class Runner
    # prefix is the command that runs a program in a container, if any.
    def initialize(env: {}, prefix: nil)
      @env = env
      @prefix = prefix
    end

    def run(*args)
      system(*command(args), exception: true)
    end

    def read(*args)
      output, status = Open3.capture2(*command(args))
      raise Error, "#{args.first} failed." unless status.success?

      output
    end

    # Pipes the first command into the second and fails if either does, so a
    # failed dump can't pass for a finished copy.
    def pipe(first, second)
      statuses = Open3.pipeline(command(first), command(second))
      failed = statuses.zip([first, second]).reject { |status, _| status.success? }
      raise Error, "#{failed.map { |_, args| args.first }.join(" and ")} failed." if failed.any?
    end

    private

    def command(args)
      return [@env, *args] unless @prefix

      [{}, *@prefix[0..-2], *@env.flat_map { |key, value| ["-e", "#{key}=#{value}"] }, @prefix.last, *args]
    end
  end
end

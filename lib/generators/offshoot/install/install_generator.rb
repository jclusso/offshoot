require 'rails/generators'

module Offshoot
  module Generators
    # Makes the two changes an app needs: the worktree suffix on its
    # development and test database names, and bin/dev starting through
    # the offshoot command.
    class InstallGenerator < ::Rails::Generators::Base
      SUFFIX = '<%= ENV["OFFSHOOT_SUFFIX"] %>'.freeze
      CONFIGS = %w[config/database.yml config/mongoid.yml].freeze
      ENVIRONMENTS = %w[development test].freeze
      SETUP_ANCHOR = /^( *)puts "\\n== Removing old logs and tempfiles =="/

      desc 'Sets this app up to run several git worktrees at once'

      def suffix_database_names
        CONFIGS.each { |file| suffix_databases(file) if exist?(file) }
      end

      # Foreman gives each process a port of its own unless PORT is set
      # before it starts, which is before the app, and so the gem, is loaded.
      def start_through_offshoot
        return manual('bin/dev', 'start your server with `bundle exec offshoot <command>`') unless exist?('bin/dev')

        content = read('bin/dev')
        if content.include?('offshoot')
          say_status :identical, 'bin/dev'
        elsif content.match?(/^exec foreman /)
          # Offshoot sets PORT: 3000 in the main checkout, its own in a worktree.
          gsub_file 'bin/dev', /^# Default to port 3000 if not specified\n/, ''
          gsub_file 'bin/dev', /^export PORT="\$\{PORT:-3000\}"\n\n?/, ''
          gsub_file 'bin/dev', /^exec foreman /, 'exec bundle exec offshoot foreman '
        elsif content.include?('exec "./bin/rails", "server"')
          gsub_file 'bin/dev', 'exec "./bin/rails", "server"', 'exec "bundle", "exec", "offshoot", "./bin/rails", "server"'
        else
          manual('bin/dev', 'start your server with `bundle exec offshoot <command>`')
        end
      end

      # Active Record apps get their copy from db:prepare. Others have no
      # such step in bin/setup, so they get one.
      def set_up_without_active_record
        return if exist?('config/database.yml') || !exist?('bin/setup')

        content = read('bin/setup')
        if content.include?('worktree:setup')
          say_status :identical, 'bin/setup'
        elsif content.match?(SETUP_ANCHOR)
          gsub_file 'bin/setup', SETUP_ANCHOR do |anchor|
            indent = anchor[/\A */]
            %(#{indent}puts "\\n== Preparing worktree =="\n#{indent}system! "bin/rails worktree:setup"\n\n#{anchor})
          end
        else
          manual('bin/setup', 'add `system! "bin/rails worktree:setup"`')
        end
      end

      def show_what_is_left
        manuals.each { |file, step| say_status :manual, "#{file}: #{step}", :yellow }
        suggest_compose
      end

      private

      # Only for an app whose compose file hasn't opted in yet.
      def suggest_compose
        file = Compose::FILES.find { |name| exist?(name) }
        return if file.nil? || read(file).match?(/^x-offshoot:/)

        say "\nTo have Offshoot start the services in #{file}, add `x-offshoot: {}` to it. " \
            'The README shows how to give each worktree a service of its own.'
      end

      def exist?(file)
        File.exist?(File.join(destination_root, file))
      end

      def read(file)
        File.read(File.join(destination_root, file))
      end

      def manuals
        @manuals ||= []
      end

      def manual(file, step)
        manuals << [file, step]
      end

      # Adds the suffix after the literal start of each development and test
      # database name, so anything after it, such as a parallel test
      # worker's number, stays last, along with the separator before it.
      def suffix_databases(file)
        section = nil
        sections = []
        found = []
        changed = false
        lines = read(file).lines.map do |line|
          # Any top-level key, quoted or not, starts another section.
          section = line[/\A["']?([^\s#"':]+)["']?:/, 1] || section
          sections |= [section]
          next line unless ENVIRONMENTS.include?(section) && line.match?(/\A\s+database:/)

          found |= [section]
          # SQLite files live in the checkout, so they're already separate.
          next line if line.include?('sqlite') || line.include?('OFFSHOOT_SUFFIX')

          suffixed = line.sub(/\A(\s+database:\s*["']?)([\w-]+?)([-_]?<%.*|["']?\s*(?:#.*)?)\z/m) { "#{$1}#{$2}#{SUFFIX}#{$3}" }
          manual(file, "add #{SUFFIX} to `#{line.strip}`") if suffixed == line
          changed ||= suffixed != line
          suffixed
        end

        # An environment with no name of its own takes one from a URL or
        # from another section.
        ((ENVIRONMENTS & sections) - found).each do |environment|
          manual(file, "add #{SUFFIX} to the #{environment} database name")
        end
        manual(file, "add #{SUFFIX} to the development and test database names") unless ENVIRONMENTS.intersect?(sections)
        return unless changed

        File.write(File.join(destination_root, file), lines.join) unless options[:pretend]
        say_status :insert, file
      end
    end
  end
end

module Offshoot
  # Copies the main checkout's primary PostgreSQL database with pg_dump,
  # which works while the main checkout's app has it open.
  class Postgres
    ADAPTERS = %w[postgresql postgis].freeze
    LIMIT = 63

    def self.applies?
      defined?(::ActiveRecord::Base) && ::Rails.application.config.paths['config/database'].existent.any?
    end

    # What would make a copy unsafe, raised before anything is replaced.
    # Keeps what it resolved for the copy that follows.
    def check
      @source = primary(configurations(nil))
      @target = primary(::ActiveRecord::Base.configurations)
      return unless @target && @source && postgres?(@target)

      Databases.ensure_separate(@source.database, @target.database, 'config/database.yml', 'A DATABASE_URL overrides that file.')
      database_names(Offshoot.name).each { |database| ensure_fits(database) }
      @runner = runner(@target)
    end

    # Without replace, a database the worktree already has is kept.
    def copy(replace:)
      if @runner
        copy_primary(@runner, @source.database, @target.database, replace)
      elsif @target && !@target.adapter.start_with?('sqlite')
        # SQLite databases in storage/ were copied with the files.
        puts "Offshoot only copies PostgreSQL databases, so #{@target.database} starts empty."
      end

      # Runs this branch's migrations and creates the databases that weren't
      # copied. Not the db:prepare task, which may be what is running this.
      ::Rake::Task['db:load_config'].invoke
      ::ActiveRecord::Tasks::DatabaseTasks.prepare_all
    end

    def prune(gone)
      config = primary(configurations(nil))
      return unless config && postgres?(config)

      runner = runner(config)
      Databases.left_by(databases(runner), gone) { |name| database_names(name) }.each do |database|
        puts "Dropping PostgreSQL database #{database}"
        drop(runner, database)
      end
    end

    private

    def copy_primary(runner, source, target, replace)
      existing = databases(runner)
      if !existing.include?(source)
        puts "#{source} doesn't exist, so #{target} starts empty."
      elsif existing.include?(target) && !replace
        puts "Keeping #{target}. Run `bin/rails worktree:clone` to replace it with a copy of #{source}."
      else
        puts "Copying #{source} to #{target}"
        drop(runner, target) if existing.include?(target)
        copy_database(runner, source, target)
      end
    end

    # PostgreSQL would cut the name short, to one that may be another
    # worktree's and that cleanup wouldn't find.
    def ensure_fits(database)
      return if database.bytesize <= LIMIT

      raise Error, "PostgreSQL cuts names to #{LIMIT} bytes, and #{database} has #{database.bytesize}. " \
                   'Shorten the database name in config/database.yml.'
    end

    def copy_database(runner, source, target)
      runner.run('createdb', target)
      created = true
      runner.pipe(
        ['pg_dump', '--format=custom', source],
        ['pg_restore', '--no-owner', '--no-acl', "--dbname=#{target}"]
      )
      copied = true
    ensure
      # A half copy would pass for a finished one, even after an interrupt.
      drop(runner, target) if created && !copied
    end

    def databases(runner)
      runner.read(
        'psql', '--dbname=postgres', '--no-psqlrc', '--tuples-only', '--no-align',
        '--command=SELECT datname FROM pg_database'
      ).split("\n")
    end

    def drop(runner, database)
      runner.run('dropdb', '--if-exists', '--force', database)
    end

    # The configuration as the named worktree reads it, or the main
    # checkout for nil.
    def configurations(name)
      Offshoot.reading_as(name) do
        ::ActiveRecord::DatabaseConfigurations.new(::Rails.application.config.database_configuration)
      end
    end

    def database_names(name)
      configurations = configurations(name)
      %w[development test].flat_map do |env|
        configurations.configs_for(env_name: env).select { |config| postgres?(config) }.map(&:database)
      end
    end

    def primary(configurations)
      configurations.configs_for(env_name: 'development', name: 'primary') ||
        configurations.configs_for(env_name: 'development').first
    end

    def postgres?(config)
      ADAPTERS.include?(config.adapter)
    end

    def runner(config)
      options = config.configuration_hash
      env = { 'PGUSER' => options[:username], 'PGPASSWORD' => options[:password] }.compact
      service, target = Databases.service_for(options[:host], Integer(options[:port] || 5432))
      if service
        Runner.new(env: env.merge('PGPORT' => target.to_s), prefix: Offshoot.compose.exec(service))
      else
        Runner.new(env: env.merge({ 'PGHOST' => options[:host], 'PGPORT' => options[:port]&.to_s }.compact))
      end
    end
  end
end

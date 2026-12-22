module Offshoot
  # Copies the main checkout's default Mongoid database with mongodump.
  class Mongo
    def self.applies?
      defined?(::Mongoid) && ::Rails.root.join('config/mongoid.yml').file?
    end

    # What would make a copy unsafe, raised before anything is replaced.
    def check
      Databases.ensure_separate(source, target, 'config/mongoid.yml')
      runner
    end

    # MongoDB creates a database the first time it's used, so one that
    # exists says nothing. The copy always replaces it.
    def copy(**)
      source = self.source
      target = self.target
      puts "Copying #{source} to #{target}"
      client.use(target).database.drop
      begin
        runner.pipe(
          ['mongodump', '--quiet', *connection, '--archive', "--db=#{source}"],
          ['mongorestore', '--quiet', *connection, '--archive', "--nsFrom=#{source}.*", "--nsTo=#{target}.*"]
        )
      rescue StandardError
        # A half copy would pass for a finished one.
        client.use(target).database.drop
        raise
      end

      create_indexes
    end

    def prune(gone)
      Databases.left_by(client.database_names, gone) { |name| database_names(name) }.each do |database|
        puts "Dropping MongoDB database #{database}"
        client.use(database).database.drop
      end
    end

    private

    def client
      ::Mongoid.default_client
    end

    def source
      databases('development', nil).fetch('default')
    end

    def target
      client.database.name
    end

    # Adds the collections and indexes this branch defines that the main
    # checkout lacks. Time series collections must exist before their indexes.
    def create_indexes
      ::Rails.application.eager_load!
      ::Mongoid.models.reject(&:embedded?).each do |model|
        model.create_collection
        model.create_indexes
      rescue ::Mongo::Error::OperationFailure => e
        warn "Skipped indexes for #{model.name}: #{e.message}"
      end
    end

    # Each client's database, as the named worktree's config names it, or
    # the main checkout's for nil.
    def databases(env, name)
      config = Offshoot.reading_as(name) do
        ::Mongoid::Config::Environment.load_yaml(::Rails.root.join('config/mongoid.yml'), env)
      end
      (config&.fetch('clients', nil) || {}).transform_values { |options| database(options) }
    end

    # As Mongoid resolves it: with a URI, only the driver's own options
    # can name another database.
    def database(options)
      return options['database'] unless options['uri']

      options.dig('options', 'database') || ::Mongo::URI.get(options['uri']).database
    end

    def database_names(name)
      %w[development test].flat_map { |env| databases(env, name).values }.uniq
    end

    def address
      client.cluster.addresses.first
    end

    def service
      @service ||= Databases.service_for(address.host, address.port) || []
    end

    def runner
      service.empty? ? Runner.new : Runner.new(prefix: Offshoot.compose.exec(service.first))
    end

    def connection
      host, port = service.empty? ? [address.host, address.port] : ['127.0.0.1', service.last]
      options = client.options
      args = ["--host=#{host}", "--port=#{port}"]
      args += ["--username=#{options[:user]}", "--password=#{options[:password]}"] if options[:user]
      args << "--authenticationDatabase=#{options[:auth_source]}" if options[:auth_source]
      args
    end
  end
end

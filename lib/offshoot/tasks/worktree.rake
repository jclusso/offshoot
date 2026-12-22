namespace :worktree do
  # These tasks drop data, so never run them against real services.
  task :development do
    abort 'Worktree tasks only run in development.' unless Rails.env.development?
  end

  desc "Copy the main checkout's data into a new worktree and clean up after deleted ones"
  task setup: :environment do
    Offshoot.prepare if Rails.env.development?
  end

  desc "Copy the main checkout's development data into this worktree again"
  task clone: %i[development environment] do
    Offshoot.copy
  end

  desc 'Drop development data left by deleted worktrees'
  task prune: %i[development environment] do
    Offshoot.prune
  end
end

# The bin/setup Rails generates runs db:prepare, so a new worktree gets its
# copy there, before its databases are created.
task 'db:prepare' => 'worktree:setup' if Rails.env.development? && defined?(ActiveRecord::Railtie)

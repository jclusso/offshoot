namespace :worktree do
  # These tasks drop data, so never run them against real services.
  task :development do
    abort "Worktree tasks only run in development." unless Rails.env.development?
  end

  desc "Copy the main checkout's development data into this worktree"
  task clone: %i[development environment] do
    Offshoot.copy
  end

  desc "Drop development data left by deleted worktrees"
  task prune: %i[development environment] do
    Offshoot.prune
  end
end
